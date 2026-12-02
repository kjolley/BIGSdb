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
# Shared sequence analysis functions for BIGSdb.
package BIGSdb::SequenceAnalysis;
use strict;
use warnings;
use 5.010;
use Exporter qw(import);
use Carp     qw(croak);
our @EXPORT_OK = qw(get_sequence_stats get_site_stats get_consensus);

sub _prepare {
	my ( $records, $options ) = @_;
	croak 'Expected an array reference of sequence records' if ref $records ne 'ARRAY';
	$options //= {};
	croak 'Expected an options hash reference' if ref $options ne 'HASH';
	my $type = $options->{'data_type'} // 'DNA';
	croak 'Invalid data type' if $type ne 'DNA' && $type ne 'peptide';
	my $alphabet = $type eq 'DNA' ? 'ACGT' : 'ACDEFGHIKLMNPQRSTVWY';
	my %valid    = map { $_ => 1 } split //, $alphabet;
	my @rows;

	foreach my $record (@$records) {
		croak 'Invalid sequence record'
		  if ref $record ne 'HASH'
		  || !defined $record->{'sequence'}
		  || ref $record->{'sequence'};
		my $weight = $record->{'weight'} // 1;
		croak 'Weight must be a positive integer' if ref $weight || $weight !~ /\A[1-9][0-9]*\z/x;
		my $sequence = uc $record->{'sequence'};
		croak 'Invalid sequence characters' if $sequence !~ /\A[A-Z*\-]*\z/x;
		push @rows, [ $sequence, 0 + $weight ];
	}
	return ( \@rows, \%valid, $type );
}

sub get_sequence_stats {
	my ( $records, $options ) = @_;
	my ( $rows,    $valid, $type ) = _prepare( $records, $options );
	my ( %lengths, %counts );
	my ( $total,   $length_sum, $valid_count, $gap_count, $ambiguous_count, $stop_count ) = (0) x 6;
	foreach my $row (@$rows) {
		my ( $seq, $weight ) = @$row;
		my $length = length $seq;
		$length           -= ( $seq =~ tr/-/-/ );
		$lengths{$length} += $weight;
		$total            += $weight;
		$length_sum       += $length * $weight;
		foreach my $char ( split //, $seq ) {
			$counts{$char} += $weight;
			if    ( $valid->{$char} )                    { $valid_count     += $weight }
			elsif ( $char eq '-' )                       { $gap_count       += $weight }
			elsif ( $type eq 'peptide' && $char eq '*' ) { $stop_count      += $weight }
			else                                         { $ambiguous_count += $weight }
		}
	}
	my @lengths = sort { $a <=> $b } keys %lengths;
	return {
		record_count    => scalar @$rows,
		sequence_count  => $total,
		length_counts   => \%lengths,
		min_length      => $lengths[0],
		max_length      => $lengths[-1],
		mean_length     => $total ? $length_sum / $total : undef,
		counts          => \%counts,
		valid_count     => $valid_count,
		gap_count       => $gap_count,
		ambiguous_count => $ambiguous_count,
		stop_count      => $stop_count,
		gc_proportion   => $type eq 'DNA'
		  && $valid_count ? ( ( $counts{'G'} // 0 ) + ( $counts{'C'} // 0 ) ) / $valid_count : undef
	};
}

sub get_site_stats {
	my ( $records, $options ) = @_;
	my ( $rows, $valid, $type ) = _prepare( $records, $options );
	return [] if !@$rows;
	my $length = length $rows->[0]->[0];
	my $total  = 0;
	foreach my $row (@$rows) {
		croak 'Sequences must have equal alignment lengths' if length $row->[0] != $length;
		$total += $row->[1];
	}
	my @sites;
	for my $i ( 0 .. $length - 1 ) {
		my %counts;
		foreach my $row (@$rows) { $counts{ substr( $row->[0], $i, 1 ) } += $row->[1] }
		my @residues = sort { $counts{$b} <=> $counts{$a} || $a cmp $b } grep { $valid->{$_} } keys %counts;
		my ( $n, $same, $entropy ) = (0) x 3;
		foreach my $r (@residues) { $n += $counts{$r}; $same += $counts{$r} * ( $counts{$r} - 1 ) }
		foreach my $r (@residues) { my $p = $counts{$r} / $n; $entropy -= $p * log($p) / log(2) }
		my $gap       = $counts{'-'} // 0;
		my $stop      = $type eq 'peptide' ? ( $counts{'*'} // 0 ) : 0;
		my $ambiguous = $total - $n - $gap - $stop;
		push @sites,
		  {
			position             => $i + 1,
			counts               => \%counts,
			sequence_count       => $total,
			valid_count          => $n,
			gap_count            => $gap,
			ambiguous_count      => $ambiguous,
			stop_count           => $stop,
			coverage             => $n / $total,
			gap_proportion       => $gap / $total,
			ambiguous_proportion => $ambiguous / $total,
			stop_proportion      => $stop / $total,
			consensus            => $residues[0],
			conservation         => $n     ? $counts{ $residues[0] } / $n    : undef,
			entropy              => $n     ? $entropy                        : undef,
			diversity            => $n > 1 ? 1 - $same / ( $n * ( $n - 1 ) ) : undef
		  };
	}
	return \@sites;
}

sub get_consensus {
	my ( $records, $options ) = @_;
	$options //= {};
	my $sites = get_site_stats( $records, $options );
	my $type  = $options->{'data_type'} // 'DNA';
	my $mode  = $options->{'mode'}      // 'majority';
	croak 'Invalid consensus mode'       if $mode ne 'majority' && $mode ne 'iupac';
	croak 'IUPAC consensus requires DNA' if $mode eq 'iupac'    && $type ne 'DNA';
	my %iupac = (
		A    => 'A',
		C    => 'C',
		G    => 'G',
		T    => 'T',
		AC   => 'M',
		AG   => 'R',
		AT   => 'W',
		CG   => 'S',
		CT   => 'Y',
		GT   => 'K',
		ACG  => 'V',
		ACT  => 'H',
		AGT  => 'D',
		CGT  => 'B',
		ACGT => 'N'
	);
	my $consensus = q();

	foreach my $site (@$sites) {
		if ( $site->{'gap_count'} == $site->{'sequence_count'} ) {
			$consensus .= '-';
			next;
		}
		if ( $mode eq 'iupac' ) {
			my $key = join q(), grep { $site->{'counts'}->{$_} } qw(A C G T);
			$consensus .= $iupac{$key} // 'N';
		} else {
			$consensus .= $site->{'consensus'} // ( $type eq 'DNA' ? 'N' : 'X' );
		}
	}
	return $consensus;
}
1;
