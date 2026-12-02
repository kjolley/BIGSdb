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
our @EXPORT_OK = qw(
  get_sequence_stats
  get_site_stats
  get_consensus
  get_length_histogram
);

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
	my ( $rows, $valid, $type ) = _prepare( $records, $options );
	$options //= {};
	my $stats = {
		record_count      => scalar @$rows,
		sequence_count    => 0,
		length_counts     => {},
		counts            => {},
		valid_count       => 0,
		gap_count         => 0,
		ambiguous_count   => 0,
		stop_count        => 0,
		gc_sequence_count => 0,
		gc_counts         => {}
	};
	my ( $length_sum, $gc_sum ) = ( 0, 0 );
	my %gc_values;
	my @individual;
	for my $i ( 0 .. $#$rows ) {
		my ( $seq, $weight ) = @{ $rows->[$i] };
		my $sequence_stats = _get_individual_stats( $seq, $valid, $type );
		$stats->{'sequence_count'}                                 += $weight;
		$stats->{'length_counts'}->{ $sequence_stats->{'length'} } += $weight;
		$length_sum                                                += $sequence_stats->{'length'} * $weight;
		foreach my $key (qw(valid_count gap_count ambiguous_count stop_count)) {
			$stats->{$key} += $sequence_stats->{$key} * $weight;
		}
		foreach my $char ( keys %{ $sequence_stats->{'counts'} } ) {
			$stats->{'counts'}->{$char} +=
			  $sequence_stats->{'counts'}->{$char} * $weight;
		}
		if ( defined $sequence_stats->{'gc_proportion'} ) {
			my $gc = $sequence_stats->{'gc_proportion'};
			$stats->{'gc_sequence_count'} += $weight;
			$gc_sum                       += $gc * $weight;
			$gc_values{$gc}               += $weight;
			my $bin = int( $gc * 100 + 1e-10 );
			$bin = 99 if $bin > 99;
			$stats->{'gc_counts'}->{$bin} += $weight;
		}
		if ( $options->{'include_sequence_stats'} ) {
			delete $sequence_stats->{'counts'};
			$sequence_stats->{'id'}     = $records->[$i]->{'id'};
			$sequence_stats->{'weight'} = $weight;
			push @individual, $sequence_stats;
		}
	}
	my @lengths = sort { $a <=> $b } keys %{ $stats->{'length_counts'} };
	my @gc      = sort { $a <=> $b } keys %gc_values;
	$stats->{'min_length'} = $lengths[0];
	$stats->{'max_length'} = $lengths[-1];
	$stats->{'mean_length'} =
		$stats->{'sequence_count'}
	  ? $length_sum / $stats->{'sequence_count'}
	  : undef;
	$stats->{'median_length'} =
	  _get_weighted_median( $stats->{'length_counts'} );
	$stats->{'gc_proportion'} =
	  $type eq 'DNA' && $stats->{'valid_count'}
	  ? ( ( $stats->{'counts'}->{'G'} // 0 ) + ( $stats->{'counts'}->{'C'} // 0 ) ) / $stats->{'valid_count'}
	  : undef;
	$stats->{'min_gc_proportion'} = $gc[0];
	$stats->{'max_gc_proportion'} = $gc[-1];
	$stats->{'mean_gc_proportion'} =
		$stats->{'gc_sequence_count'}
	  ? $gc_sum / $stats->{'gc_sequence_count'}
	  : undef;
	$stats->{'median_gc_proportion'} = _get_weighted_median( \%gc_values );
	$stats->{'sequence_stats'}       = \@individual
	  if $options->{'include_sequence_stats'};
	return $stats;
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

sub get_length_histogram {
	my ( $counts, $options ) = @_;
	$options //= {};
	my $max_bins = $options->{'max_bins'} // 40;
	croak 'Invalid maximum number of bins'
	  if $max_bins !~ /\A[1-9][0-9]*\z/x;
	my @lengths = sort { $a <=> $b } keys %$counts;
	return [] if !@lengths;
	my $min_length = $lengths[0];
	my $max_length = $lengths[-1];
	my $range      = $max_length - $min_length + 1;
	my $width      = 1;

	if ( $range > $max_bins ) {
		my $scale = 1;
	  WIDTH: while (1) {
			foreach my $factor ( 1, 2, 5 ) {
				my $candidate = $factor * $scale;
				if ( $candidate * $max_bins >= $range ) {
					$width = $candidate;
					last WIDTH;
				}
			}
			$scale *= 10;
		}
	}
	my %bins;
	foreach my $length (@lengths) {
		my $start = $min_length + int( ( $length - $min_length ) / $width ) * $width;
		$bins{$start} += $counts->{$length};
	}
	my @histogram;
	for ( my $start = $min_length ; $start <= $max_length ; $start += $width ) {
		my $end   = $start + $width - 1;
		my $label = $width == 1 ? "$start" : "$start-$end";
		push @histogram,
		  {
			label => $label,
			min   => $start,
			max   => $end,
			value => $bins{$start} // 0
		  };
	}
	return \@histogram;
}

sub _get_individual_stats {
	my ( $seq, $valid, $type ) = @_;
	my $stats = {
		length          => length $seq,
		counts          => {},
		valid_count     => 0,
		gap_count       => 0,
		ambiguous_count => 0,
		stop_count      => 0,
		gc_proportion   => undef
	};
	foreach my $char ( split //x, $seq ) {
		$stats->{'counts'}->{$char}++;
		if ( $valid->{$char} ) {
			$stats->{'valid_count'}++;
		} elsif ( $char eq '-' ) {
			$stats->{'gap_count'}++;
		} elsif ( $type eq 'peptide' && $char eq '*' ) {
			$stats->{'stop_count'}++;
		} else {
			$stats->{'ambiguous_count'}++;
		}
	}
	$stats->{'length'} -= $stats->{'gap_count'};
	if ( $type eq 'DNA' && $stats->{'valid_count'} ) {
		my $gc_count = ( $stats->{'counts'}->{'G'} // 0 ) + ( $stats->{'counts'}->{'C'} // 0 );
		$stats->{'gc_proportion'} = $gc_count / $stats->{'valid_count'};
	}
	return $stats;
}

sub _get_weighted_median {
	my ($counts) = @_;
	my $total = 0;
	$total += $_ foreach values %$counts;
	return if !$total;
	my $lower_rank = int( ( $total + 1 ) / 2 );
	my $upper_rank = int( ( $total + 2 ) / 2 );
	my ( $lower_value, $upper_value );
	my $cumulative = 0;

	foreach my $value ( sort { $a <=> $b } keys %$counts ) {
		$cumulative += $counts->{$value};
		if ( !defined $lower_value && $cumulative >= $lower_rank ) {
			$lower_value = $value;
		}
		if ( $cumulative >= $upper_rank ) {
			$upper_value = $value;
			last;
		}
	}
	return ( $lower_value + $upper_value ) / 2;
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
