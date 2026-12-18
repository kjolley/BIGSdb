#Written by Keith Jolley
#Copyright (c) 2026, University of Oxford
#E-mail: keith.jolley@biology.ox.ac.uk
#
#This file is part of Bacterial Isolate Genome Sequence Database (BIGSdb).
#
#BIGSdb is free software: you can redistribute it and/or modify
#it under the terms of the GNU General Public License as published by
#the Free Software Foundation, either version 3 of the License, or
#(at your option) any later version.
#
#BIGSdb is distributed in the hope that it will be useful,
#but WITHOUT ANY WARRANTY; without even the implied warranty of
#MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
#GNU General Public License for more details.
#
#You should have received a copy of the GNU General Public License
#along with BIGSdb.  If not, see <http://www.gnu.org/licenses/>.
package BIGSdb::SequenceAlignment;
use strict;
use warnings;
use 5.010;
use Exporter   qw(import);
use Carp       qw(croak);
use File::Temp qw(tempdir);
use File::Path qw(remove_tree);
use POSIX      qw(_exit);
use constant MAX_ALIGNMENT_SEQUENCES => 20_000;
use constant MAX_ALIGNMENT_RESIDUES  => 100_000_000;
our @EXPORT_OK = qw(
  write_fasta
  read_fasta
  align_sequences
  validate_alignment
  align_protein_sequences
  MAX_ALIGNMENT_SEQUENCES
  MAX_ALIGNMENT_RESIDUES
);


sub write_fasta {
	my ( $filename, $records ) = @_;
	open( my $fh, '>', $filename ) or croak "Cannot open $filename: $!";
	foreach my $record (@$records) {
		my $id  = $record->{'id'};
		my $seq = $record->{'sequence'};
		croak 'Invalid FASTA identifier' if !defined $id  || $id  !~ /\A[^\s>]+\z/x;
		croak 'Invalid sequence'         if !defined $seq || $seq !~ /\A[A-Za-z*\-]+\z/x;
		print {$fh} ">$id\n$seq\n" or croak "Cannot write $filename: $!";
	}
	close $fh or croak "Cannot close $filename: $!";
	return;
}

sub read_fasta {
	my ($filename) = @_;
	open( my $fh, '<', $filename ) or croak "Cannot open $filename: $!";
	my @records;
	while ( my $line = <$fh> ) {
		$line =~ s/\s+\z//x;
		next if !length $line;
		if ( $line =~ /\A>(\S+)(?:\s.*)?\z/x ) {
			push @records, { id => $1, sequence => q() };
		} else {
			croak 'Invalid FASTA sequence' if !@records || $line !~ /\A[A-Za-z*\-]+\z/x;
			$records[-1]->{'sequence'} .= $line;
		}
	}
	close $fh or croak "Cannot close $filename: $!";
	return \@records;
}

sub validate_alignment {
	my ( $input, $output ) = @_;
	croak 'Alignment sequence count differs from input' if @$input != @$output;
	my %aligned;
	my $length;
	foreach my $record (@$output) {
		my $id  = $record->{'id'};
		my $seq = $record->{'sequence'};
		croak 'Invalid alignment record'       if !defined $id || !defined $seq || $seq !~ /\A[A-Za-z*\-]+\z/x;
		croak 'Duplicate alignment identifier' if exists $aligned{$id};
		$length //= length $seq;
		croak 'Unequal alignment lengths' if length $seq != $length;
		$aligned{$id} = $seq;
	}
	my @result;
	foreach my $record (@$input) {
		my $id = $record->{'id'};
		croak 'Missing or duplicate input identifier' if !defined $id || !exists $aligned{$id};
		my $seq      = delete $aligned{$id};
		my $original = uc $record->{'sequence'};
		my $ungapped = uc $seq;
		$original =~ s/-//gx;
		$ungapped =~ s/-//gx;
		croak 'Alignment altered sequence contents' if $original ne $ungapped;
		push @result, { %$record, sequence => $seq };
	}
	return \@result;
}

sub align_sequences {
	my ( $records, $options ) = @_;
	$options //= {};
	croak 'Expected sequence records' if ref $records ne 'ARRAY';
	my @input;
	foreach my $record (@$records) {
		croak 'Invalid sequence record'
		  if ref $record ne 'HASH'
		  || !defined $record->{'sequence'}
		  || $record->{'sequence'} !~ /\A[A-Za-z*\-]+\z/x
		  || $record->{'sequence'} !~ /[A-Za-z*]/x;
		push @input, { id => 'seq' . ( @input + 1 ), sequence => $record->{'sequence'} };
	}
	return [ map { +{%$_} } @$records ] if @$records < 2;
	my $mafft  = $options->{'mafft_path'};
	my $muscle = $options->{'muscle_path'};
	croak 'No executable aligner configured' if !( defined $mafft && -x $mafft ) && !( defined $muscle && -x $muscle );
	my $dir = tempdir( 'BIGSdb_alignment_XXXXXXXX', DIR => $options->{'tmp_dir'}, CLEANUP => 1 );
	my $result;
	my $ok = eval {
		write_fasta( "$dir/input.fasta", \@input );
		_run_aligner( $dir, $options );
		my $output    = read_fasta("$dir/output.fasta");
		my $validated = validate_alignment( \@input, $output );
		$result =
		  [ map { +{ %{ $records->[$_] }, sequence => $validated->[$_]->{'sequence'} } } 0 .. $#$records ];
		1;
	};
	my $error = $@;
	remove_tree($dir);
	croak $error if !$ok;
	return $result;
}

sub align_protein_sequences {
	my ( $records, $options ) = @_;
	$options //= {};
	croak 'Expected sequence records'
	  if ref $records ne 'ARRAY';
	my @masked;
	foreach my $record (@$records) {
		croak 'Invalid protein sequence'
		  if ref $record ne 'HASH'
		  || !defined $record->{'sequence'}
		  || $record->{'sequence'} !~ /\A[A-Za-z*]+\z/x;
		my $sequence = $record->{'sequence'};
		$sequence =~ tr/*/X/;
		push @masked, { %$record, sequence => $sequence };
	}
	my $aligned = align_sequences(
		\@masked,
		{
			%$options, data_type => 'peptide'
		}
	);
	my @restored;
	for my $i ( 0 .. $#$records ) {
		my $sequence = _restore_protein_stops( $records->[$i]->{'sequence'}, $aligned->[$i]->{'sequence'} );
		push @restored, { %{ $records->[$i] }, sequence => $sequence };
	}
	return validate_alignment( $records, \@restored );
}

sub _restore_protein_stops {
	my ( $original, $aligned ) = @_;
	my @original = split //x, $original;
	my @aligned  = split //x, $aligned;
	my $position = 0;
	foreach my $residue (@aligned) {
		next if $residue eq '-';
		croak 'Protein alignment exceeds original sequence length'
		  if $position >= @original;
		$residue = '*' if $original[$position] eq '*';
		$position++;
	}
	croak 'Protein alignment is shorter than original sequence'
	  if $position != @original;
	return join q(), @aligned;
}

sub _run_aligner {
	my ( $dir, $options ) = @_;
	my $mafft = $options->{'mafft_path'};
	my @command;
	if ( defined $mafft && -x $mafft ) {
		my $threads = $options->{'mafft_threads'} // 1;
		croak 'Invalid MAFFT thread count' if $threads !~ /\A[1-9][0-9]*\z/x;
		@command = ( $mafft, '--thread', $threads, '--quiet', '--preservecase' );
		my $data_type = $options->{'data_type'};
		if ( defined $data_type ) {
			croak 'Invalid alignment data type'
			  if $data_type ne 'DNA' && $data_type ne 'peptide';
			push @command, $data_type eq 'DNA' ? '--nuc' : '--amino';
		}
		push @command, "$dir/input.fasta";
	} else {
		@command = ( $options->{'muscle_path'}, '-in', "$dir/input.fasta", '-fastaout', "$dir/output.fasta", '-quiet' );
	}
	my $pid = fork;
	croak "Cannot fork aligner: $!" if !defined $pid;
	if ( !$pid ) {
		open STDIN,  '<', '/dev/null'           or _exit(126);
		open STDOUT, '>', "$dir/aligner.stdout" or _exit(126);
		open STDERR, '>', "$dir/aligner.log"    or _exit(126);
		exec { $command[0] } @command or _exit(127);
	}
	my $waited;
	do { $waited = waitpid( $pid, 0 ) } while $waited == -1 && $!{'EINTR'};
	croak 'Cannot wait for aligner' if $waited != $pid;
	my $status = $?;
	croak "Aligner failed (wait status $status)" if $status;
	if ( defined $mafft && -x $mafft ) {
		rename "$dir/aligner.stdout", "$dir/output.fasta" or croak "Cannot rename alignment output: $!";
	}
	return;
}
1;
