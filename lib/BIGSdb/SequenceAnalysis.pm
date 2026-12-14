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
package BIGSdb::SequenceAnalysis;
use strict;
use warnings;
use 5.010;
use Bio::Tools::CodonTable;
use Exporter qw(import);
use Carp     qw(croak);
our @EXPORT_OK = qw(
  get_sequence_stats
  get_site_stats
  get_consensus
  get_length_histogram
  translate_records
  group_identical_sequences
  get_alignment_summary
  get_consensus_from_sites
  get_codon_usage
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

sub get_alignment_summary {
	my ( $sites, $options ) = @_;
	$options //= {};
	croak 'Expected an array reference of site statistics'
	  if ref $sites ne 'ARRAY';
	croak 'Expected an options hash reference'
	  if ref $options ne 'HASH';
	my $type = $options->{'data_type'} // 'DNA';
	croak 'Invalid data type'
	  if $type ne 'DNA' && $type ne 'peptide';
	my $alphabet = $type eq 'DNA' ? 'ACGT' : 'ACDEFGHIKLMNPQRSTVWY';
	my %valid    = map { $_ => 1 } split //x, $alphabet;
	my $summary  = {
		alignment_length             => scalar @$sites,
		sequence_count               => @$sites ? $sites->[0]->{'sequence_count'} : 0,
		substitution_polymorphic     => 0,
		fully_conserved              => 0,
		positions_with_gaps          => 0,
		positions_with_gap_variation => 0,
		positions_with_ambiguity     => 0,
		positions_with_stops         => 0,
		positions_without_valid_data => 0,
		positions_with_variation     => 0
	};
	my @metrics = qw(
	  entropy conservation diversity coverage
	  gap_proportion ambiguous_proportion stop_proportion
	);
	my ( %sums, %counts );

	foreach my $site (@$sites) {
		_update_alignment_summary( $summary, $site, \%valid );
		foreach my $metric (@metrics) {
			next if !defined $site->{$metric};
			$sums{$metric} += $site->{$metric};
			$counts{$metric}++;
		}
	}
	foreach my $metric (@metrics) {
		$summary->{"mean_$metric"} =
			$counts{$metric}
		  ? $sums{$metric} / $counts{$metric}
		  : undef;
		$summary->{"${metric}_site_count"} = $counts{$metric} // 0;
	}
	return $summary;
}

sub _update_alignment_summary {
	my ( $summary, $site, $valid ) = @_;
	my $counts         = $site->{'counts'};
	my $total          = $site->{'sequence_count'};
	my $valid_residues = grep { $valid->{$_} && $counts->{$_} } keys %$counts;
	$summary->{'substitution_polymorphic'}++
	  if $valid_residues > 1;
	$summary->{'fully_conserved'}++
	  if $valid_residues == 1 && $site->{'valid_count'} == $total;
	$summary->{'positions_with_gaps'}++
	  if $site->{'gap_count'};
	$summary->{'positions_with_gap_variation'}++
	  if $site->{'gap_count'} && $site->{'gap_count'} < $total;
	$summary->{'positions_with_ambiguity'}++
	  if $site->{'ambiguous_count'};
	$summary->{'positions_with_stops'}++
	  if $site->{'stop_count'};
	$summary->{'positions_without_valid_data'}++
	  if !$site->{'valid_count'};
	$summary->{'positions_with_variation'}++
	  if keys %$counts > 1;
	return;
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
	return get_consensus_from_sites( $sites, $options );
}

sub get_consensus_from_sites {
	my ( $sites, $options ) = @_;
	$options //= {};
	croak 'Expected an array reference of site statistics'
	  if ref $sites ne 'ARRAY';
	my $type = $options->{'data_type'} // 'DNA';
	my $mode = $options->{'mode'}      // 'majority';
	croak 'Invalid data type'
	  if $type ne 'DNA' && $type ne 'peptide';
	croak 'Invalid consensus mode'
	  if $mode ne 'majority' && $mode ne 'iupac';
	croak 'IUPAC consensus requires DNA'
	  if $mode eq 'iupac' && $type ne 'DNA';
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

sub translate_records {
	my ( $records, $options ) = @_;
	$options //= {};
	croak 'Expected an options hash reference'
	  if ref $options ne 'HASH';
	my $orf               = $options->{'orf'}               // 1;
	my $translation_table = $options->{'translation_table'} // 11;
	croak 'Invalid reading frame'
	  if ref $orf || $orf !~ /\A[1-6]\z/x;
	my ( $rows, undef, undef ) =
	  _prepare( $records, { data_type => 'DNA' } );
	my $codon_table = _get_codon_table($translation_table);
	my @translated;

	for my $i ( 0 .. $#$rows ) {
		my ( $sequence, $weight ) = @{ $rows->[$i] };
		croak 'Invalid nucleotide sequence for translation'
		  if $sequence !~ /\A[ACGTRYSWKMBDHVN]*\z/x;
		my $result = _translate_sequence( $sequence, $orf, $codon_table );
		push @translated,
		  {
			%{ $records->[$i] },
			sequence          => $result->{'sequence'},
			weight            => $weight,
			translation_stats => $result->{'stats'}
		  };
	}
	return \@translated;
}

sub _get_coding_sequence {
	my ( $sequence, $orf ) = @_;
	my $offset = ( $orf - 1 ) % 3;
	if ( $orf > 3 ) {
		$sequence = reverse $sequence;
		$sequence =~ tr/ACGTRYSWKMBDHVN/TGCAYRSWMKVHDBN/;
	}
	my $frame_length =
		length $sequence > $offset
	  ? length($sequence) - $offset
	  : 0;
	my $remainder     = $frame_length % 3;
	my $coding_length = $frame_length - $remainder;
	my $coding_sequence =
	  $coding_length
	  ? substr( $sequence, $offset, $coding_length )
	  : q();
	return ( $coding_sequence, $remainder );
}

sub _translate_sequence {
	my ( $sequence, $orf, $codon_table ) = @_;
	my $nucleotide_length = length $sequence;
	my ( $coding_sequence, $remainder ) = _get_coding_sequence( $sequence, $orf );
	my $coding_length = length $coding_sequence;
	my $protein       = q();
	for ( my $i = 0 ; $i < $coding_length ; $i += 3 ) {
		my $codon = substr( $coding_sequence, $i, 3 );
		$protein .= uc $codon_table->translate($codon);
	}
	my $terminal_stop   = $protein =~ s/\*\z//x ? 1 : 0;
	my $internal_stops  = $protein =~ tr/*/*/;
	my $ambiguous_count = 0;
	foreach my $residue ( split //x, $protein ) {
		$ambiguous_count++
		  if $residue !~ /\A[ACDEFGHIKLMNPQRSTVWY*]\z/x;
	}
	return {
		sequence => $protein,
		stats    => {
			nucleotide_length => $nucleotide_length,
			coding_length     => $coding_length,
			protein_length    => length $protein,
			orf               => $orf,
			translation_table => $codon_table->id,
			terminal_stop     => $terminal_stop,
			internal_stops    => $internal_stops,
			ambiguous_count   => $ambiguous_count,
			incomplete_codon  => $remainder
		}
	};
}

sub _get_codon_table {
	my ($translation_table) = @_;
	croak 'Invalid translation table'
	  if ref $translation_table
	  || $translation_table !~ /\A[1-9][0-9]*\z/x;
	my $codon_table = Bio::Tools::CodonTable->new( -id => $translation_table );
	croak 'Unsupported translation table'
	  if $codon_table->id != $translation_table;
	return $codon_table;
}

sub get_codon_usage {
	my ( $records, $options ) = @_;
	$options //= {};
	croak 'Expected an options hash reference'
	  if ref $options ne 'HASH';
	my $orf               = $options->{'orf'}               // 1;
	my $translation_table = $options->{'translation_table'} // 11;
	croak 'Invalid reading frame'
	  if ref $orf || $orf !~ /\A[1-6]\z/x;
	my ( $rows, undef, undef ) =
	  _prepare( $records, { data_type => 'DNA' } );
	my $codon_table = _get_codon_table($translation_table);
	my $stats       = _count_codons( $rows, $orf );
	$stats->{'orf'}               = $orf;
	$stats->{'translation_table'} = $translation_table;
	$stats->{'record_count'}      = scalar @$rows;
	$stats->{'codons'} = _get_codon_usage_rows( $stats->{'counts'}, $stats->{'valid_codon_count'}, $codon_table );
	return $stats;
}

sub _count_codons {
	my ( $rows, $orf ) = @_;
	my $stats = {
		sequence_count              => 0,
		complete_codon_count        => 0,
		valid_codon_count           => 0,
		ambiguous_codon_count       => 0,
		incomplete_sequence_count   => 0,
		incomplete_nucleotide_count => 0,
		counts                      => {}
	};
	my @valid = ( 0, 0, 0 );
	my @gc    = ( 0, 0, 0 );
	foreach my $row (@$rows) {
		my ( $sequence, $weight ) = @$row;
		croak 'Invalid nucleotide sequence for codon usage'
		  if $sequence !~ /\A[ACGTRYSWKMBDHVN]*\z/x;
		$stats->{'sequence_count'} += $weight;
		my ( $coding_sequence, $remainder ) = _get_coding_sequence( $sequence, $orf );
		if ($remainder) {
			$stats->{'incomplete_sequence_count'}   += $weight;
			$stats->{'incomplete_nucleotide_count'} += $remainder * $weight;
		}
		my $length = length $coding_sequence;
		for ( my $i = 0 ; $i < $length ; $i += 3 ) {
			my $codon = substr( $coding_sequence, $i, 3 );
			$stats->{'complete_codon_count'} += $weight;
			if ( $codon =~ /\A[ACGT]{3}\z/x ) {
				$stats->{'counts'}->{$codon}  += $weight;
				$stats->{'valid_codon_count'} += $weight;
			} else {
				$stats->{'ambiguous_codon_count'} += $weight;
			}
			foreach my $position ( 0 .. 2 ) {
				my $base = substr( $codon, $position, 1 );
				$valid[$position] += $weight
				  if $base =~ /\A[ACGT]\z/x;
				$gc[$position] += $weight
				  if $base eq 'G' || $base eq 'C';
			}
		}
	}
	my $total_valid = $valid[0] + $valid[1] + $valid[2];
	my $total_gc    = $gc[0] + $gc[1] + $gc[2];
	$stats->{'gc_proportion'} = $total_valid ? $total_gc / $total_valid : undef;
	foreach my $position ( 0 .. 2 ) {
		my $number = $position + 1;
		$stats->{"gc${number}_proportion"} =
			$valid[$position]
		  ? $gc[$position] / $valid[$position]
		  : undef;
	}
	$stats->{'valid_nucleotide_count'} = $total_valid;
	$stats->{'gc_nucleotide_count'}    = $total_gc;
	return $stats;
}

sub _get_codon_usage_rows {
	my ( $counts, $total, $codon_table ) = @_;
	my %amino_acids;
	my %amino_acid_counts;
	my %degeneracy;
	foreach my $base1 (qw(A C G T)) {
		foreach my $base2 (qw(A C G T)) {
			foreach my $base3 (qw(A C G T)) {
				my $codon      = "$base1$base2$base3";
				my $amino_acid = uc $codon_table->translate($codon);
				$amino_acids{$codon} = $amino_acid;
				$degeneracy{$amino_acid}++;
				$amino_acid_counts{$amino_acid} += $counts->{$codon} // 0;
			}
		}
	}
	my @rows;
	foreach my $codon ( sort { $amino_acids{$a} cmp $amino_acids{$b} || $a cmp $b } keys %amino_acids ) {
		my $amino_acid = $amino_acids{$codon};
		my $count      = $counts->{$codon} // 0;
		my $aa_count   = $amino_acid_counts{$amino_acid};
		my $fraction   = $aa_count ? $count / $aa_count : undef;
		push @rows,
		  {
			codon      => $codon,
			amino_acid => $amino_acid,
			count      => $count,
			fraction   => $fraction,
			frequency  => $total ? 1000 * $count / $total
			: undef,
			rscu => defined $fraction ? $fraction * $degeneracy{$amino_acid}
			: undef
		  };
	}
	return \@rows;
}

sub group_identical_sequences {
	my ($records) = @_;
	my ( $rows, undef, undef ) =
	  _prepare( $records, { data_type => 'peptide' } );
	my %groups;
	for my $i ( 0 .. $#$rows ) {
		my ( $sequence, $weight ) = @{ $rows->[$i] };
		my $id = $records->[$i]->{'id'};
		croak 'Sequence identifier required for grouping'
		  if !defined $id || ref $id || $id eq q();
		$groups{$sequence} //= {
			sequence   => $sequence,
			weight     => 0,
			allele_ids => []
		};
		$groups{$sequence}->{'weight'} += $weight;
		push @{ $groups{$sequence}->{'allele_ids'} }, $id;
	}
	my @grouped;
	my $group_number = 0;
	foreach my $sequence ( sort { $groups{$b}->{'weight'} <=> $groups{$a}->{'weight'} || $a cmp $b } keys %groups ) {
		$group_number++;
		push @grouped,
		  {
			id => "protein_$group_number",
			%{ $groups{$sequence} }
		  };
	}
	return \@grouped;
}
1;
