#!/usr/bin/env perl
use strict;
use warnings;
use Test::More;
use BIGSdb::SequenceAnalysis
  qw(get_sequence_stats get_site_stats get_consensus get_length_histogram get_alignment_summary
  get_consensus_from_sites);
my $rows = [ { sequence => 'ACG-' }, { sequence => 'ATGN' }, { sequence => 'ATGA', weight => 2 } ];
my $s    = get_site_stats($rows);
is scalar @$s,              4,   'alignment length';
is $s->[0]{'entropy'},      0,   'invariant entropy';
is $s->[1]{'counts'}{'T'},  3,   'weighted count';
is $s->[1]{'conservation'}, .75, 'conservation';
ok abs( $s->[1]{'entropy'} - .811278124459 ) < 1e-10, 'entropy';
is $s->[1]{'diversity'},                        .5,     'diversity';
is $s->[3]{'coverage'},                         .5,     'coverage';
is $s->[3]{'gap_count'},                        1,      'gap';
is $s->[3]{'ambiguous_count'},                  1,      'ambiguity';
is get_consensus($rows),                        'ATGA', 'majority';
is get_consensus( $rows, { mode => 'iupac' } ), 'AYGA', 'IUPAC';
my $summary = get_sequence_stats($rows);
is $summary->{'record_count'},   3,    'records';
is $summary->{'sequence_count'}, 4,    'weighted count';
is $summary->{'mean_length'},    3.75, 'ungapped length';
is $summary->{'valid_count'},    14,   'valid residues';
ok abs( $summary->{'gc_proportion'} - 5 / 14 ) < 1e-10, 'GC';
my $p = get_site_stats( [ { sequence => 'A*X-' }, { sequence => 'CAX-' } ], { data_type => 'peptide' } );
is $p->[1]{'stop_count'},                                                   1,      'stop';
is $p->[2]{'entropy'},                                                      undef,  'no valid residues';
is $p->[1]{'diversity'},                                                    undef,  'one valid residue';
is get_consensus( [ { sequence => 'A*X-' } ], { data_type => 'peptide' } ), 'AXX-', 'peptide consensus';
is_deeply get_site_stats( [] ), [], 'empty';
is get_consensus( [] ),                       '',    'empty consensus';
is get_sequence_stats( [] )->{'mean_length'}, undef, 'empty mean';
is_deeply get_site_stats( [ { sequence => '' } ] ), [], 'zero length';
my $multi = get_site_stats( [ map { { sequence => $_ } } qw(A C G T) ] );
is $multi->[0]{'entropy'},                                  2,   'four residues';
is $multi->[0]{'diversity'},                                1,   'all different';
is get_consensus( [ map { { sequence => $_ } } qw(T A) ] ), 'A', 'deterministic tie';

foreach my $bad (
	[ { sequence => 'A' }, { sequence => 'AA' } ],
	[ { sequence => 'A', weight => 0 } ],
	[ { sequence => 'A', weight => 1.5 } ],
	[ { sequence => 'A C' } ]
  )
{
	eval { get_site_stats($bad) };
	ok $@, 'invalid input rejected';
}
subtest 'Extended sequence statistics' => sub {
	my $records =
	  [ { id => '1', sequence => 'AATT' }, { id => '2', sequence => 'GGCCGGCC' }, { id => '3', sequence => 'NNNN' } ];
	my $stats = get_sequence_stats(
		$records,
		{
			data_type              => 'DNA',
			include_sequence_stats => 1
		}
	);
	is( $stats->{'record_count'},  3, 'Three sequence records' );
	is( $stats->{'min_length'},    4, 'Minimum length' );
	is( $stats->{'max_length'},    8, 'Maximum length' );
	is( $stats->{'median_length'}, 4, 'Median length' );
	cmp_ok( abs( $stats->{'mean_length'} - 16 / 3 ), '<', 1e-10, 'Mean length' );
	is( $stats->{'gc_sequence_count'},    2,   'Two calculable GC values' );
	is( $stats->{'min_gc_proportion'},    0,   'Minimum GC content' );
	is( $stats->{'max_gc_proportion'},    1,   'Maximum GC content' );
	is( $stats->{'mean_gc_proportion'},   0.5, 'Mean allele GC content' );
	is( $stats->{'median_gc_proportion'}, 0.5, 'Median allele GC content' );
	cmp_ok( abs( $stats->{'gc_proportion'} - 2 / 3 ), '<', 1e-10, 'Aggregate GC content' );
	is_deeply( $stats->{'gc_counts'}, { 0 => 1, 99 => 1 }, 'Zero and 100 percent assigned to valid bins' );
	is( $stats->{'sequence_stats'}->[0]->{'id'}, '1', 'Allele identifier retained' );
	ok(
		!defined $stats->{'sequence_stats'}->[2]->{'gc_proportion'},
		'Entirely ambiguous sequence has undefined GC content'
	);
};
subtest 'Weighted sequence statistics' => sub {
	my $stats = get_sequence_stats( [ { sequence => 'AAAA', weight => 3 }, { sequence => 'GGGGGGGG', weight => 1 } ],
		{ data_type => 'DNA' } );
	is( $stats->{'sequence_count'},       4,    'Weighted sequence count' );
	is( $stats->{'mean_length'},          5,    'Weighted mean length' );
	is( $stats->{'median_length'},        4,    'Weighted median length' );
	is( $stats->{'mean_gc_proportion'},   0.25, 'Weighted mean GC' );
	is( $stats->{'median_gc_proportion'}, 0,    'Weighted median GC' );
	ok( !exists $stats->{'sequence_stats'}, 'Individual statistics omitted unless requested' );
};
subtest 'GC histogram boundaries' => sub {
	my $stats = get_sequence_stats(
		[
			{ sequence => 'A' x 100 },
			{ sequence => ( 'G' x 49 ) . ( 'A' x 51 ) },
			{ sequence => ( 'G' x 50 ) . ( 'A' x 50 ) },
			{ sequence => 'G' x 100 }
		],
		{ data_type => 'DNA' }
	);
	is_deeply( $stats->{'gc_counts'}, { 0 => 1, 49 => 1, 50 => 1, 99 => 1 }, 'GC histogram boundary handling' );
};
subtest 'Ungapped sequence lengths' => sub {
	my $stats = get_sequence_stats( [ { sequence => 'A-GT' }, { sequence => 'ACGT' } ], { data_type => 'DNA' } );
	is( $stats->{'min_length'},    3,   'Gap excluded from length' );
	is( $stats->{'median_length'}, 3.5, 'Even-numbered median' );
	is( $stats->{'gap_count'},     1,   'Gap counted separately' );
};
subtest 'Peptide composition statistics' => sub {
	my $stats = get_sequence_stats( [ { sequence => 'MAK' }, { sequence => 'MA*' }, { sequence => 'MAX' } ],
		{ data_type => 'peptide' } );
	is( $stats->{'stop_count'},        1, 'Stop character counted' );
	is( $stats->{'ambiguous_count'},   1, 'Ambiguous residue counted' );
	is( $stats->{'gc_sequence_count'}, 0, 'No peptide GC values' );
	ok( !defined $stats->{'mean_gc_proportion'}, 'Undefined peptide GC' );
};
subtest 'Length histogram' => sub {
	my $histogram = get_length_histogram( { 100 => 2, 102 => 3 } );
	is_deeply(
		$histogram,
		[
			{ label => '100', min => 100, max => 100, value => 2 },
			{ label => '101', min => 101, max => 101, value => 0 },
			{ label => '102', min => 102, max => 102, value => 3 }
		],
		'Contiguous bins including empty intervals'
	);
	my $large = get_length_histogram( { 100 => 10, 500 => 20, 1000 => 30 }, { max_bins => 40 } );
	cmp_ok( scalar @$large, '<=', 40, 'Maximum bin count respected' );
	my $total = 0;
	$total += $_->{'value'} foreach @$large;
	is( $total, 60, 'Binning preserves observation count' );
	is_deeply( get_length_histogram( {} ), [], 'Empty histogram' );
};
subtest 'Empty extended statistics' => sub {
	my $stats = get_sequence_stats(
		[],
		{
			data_type              => 'DNA',
			include_sequence_stats => 1
		}
	);
	is( $stats->{'sequence_count'}, 0, 'No observations' );
	ok( !defined $stats->{'median_length'},        'Undefined median length' );
	ok( !defined $stats->{'median_gc_proportion'}, 'Undefined median GC' );
	is_deeply( $stats->{'sequence_stats'}, [], 'Empty individual statistics' );
};
subtest 'Alignment summary with mixed nucleotide variation' => sub {
	my $records =
	  [ { sequence => 'AAGC-N' }, { sequence => 'AG-C-N' }, { sequence => 'AANC-N' }, { sequence => 'AAGC-N' } ];
	my $sites = get_site_stats( $records, { data_type => 'DNA' } );
	$summary = get_alignment_summary( $sites, { data_type => 'DNA' } );
	is( $summary->{'alignment_length'},             6, 'Six alignment positions' );
	is( $summary->{'sequence_count'},               4, 'Four allele definitions' );
	is( $summary->{'substitution_polymorphic'},     1, 'One substitution-polymorphic position' );
	is( $summary->{'fully_conserved'},              2, 'Two fully conserved positions' );
	is( $summary->{'positions_with_gaps'},          2, 'Two positions with gaps' );
	is( $summary->{'positions_with_gap_variation'}, 1, 'One position with gap variation' );
	is( $summary->{'positions_with_ambiguity'},     2, 'Two positions with ambiguity' );
	is( $summary->{'positions_without_valid_data'}, 2, 'Two positions without valid residues' );
	is( $summary->{'positions_with_variation'},     2, 'Two positions with legacy character variation' );
	is( $summary->{'positions_with_stops'},         0, 'No protein stops' );
	is( $summary->{'entropy_site_count'},           4, 'Four entropy observations' );
	is( $summary->{'conservation_site_count'},      4, 'Four conservation observations' );
	is( $summary->{'diversity_site_count'},         4, 'Four diversity observations' );
	is( $summary->{'coverage_site_count'},          6, 'Six coverage observations' );
	cmp_ok( abs( $summary->{'mean_conservation'} - 0.9375 ),
		'<', 1e-10, 'Mean conservation excludes missing positions' );
	cmp_ok( abs( $summary->{'mean_diversity'} - 0.125 ),  '<', 1e-10, 'Correct mean pairwise diversity' );
	cmp_ok( abs( $summary->{'mean_coverage'} - 3.5 / 6 ), '<', 1e-10, 'Correct mean coverage' );
};
subtest 'Fully conserved alignment summary' => sub {
	my $sites = get_site_stats( [ { sequence => 'ACGT' }, { sequence => 'ACGT' } ] );
	$summary = get_alignment_summary($sites);
	is( $summary->{'alignment_length'},         4, 'Four positions' );
	is( $summary->{'fully_conserved'},          4, 'All positions conserved' );
	is( $summary->{'substitution_polymorphic'}, 0, 'No substitutions' );
	is( $summary->{'positions_with_variation'}, 0, 'No character variation' );
	is( $summary->{'mean_entropy'},             0, 'Zero entropy' );
	is( $summary->{'mean_diversity'},           0, 'Zero diversity' );
	is( $summary->{'mean_conservation'},        1, 'Complete conservation' );
	is( $summary->{'mean_coverage'},            1, 'Complete coverage' );
};
subtest 'Ambiguous residues are not substitutions' => sub {
	my $sites = get_site_stats( [ { sequence => 'AN' }, { sequence => 'NN' } ] );
	$summary = get_alignment_summary($sites);
	is( $summary->{'substitution_polymorphic'},     0, 'No substitutions' );
	is( $summary->{'fully_conserved'},              0, 'No fully conserved positions' );
	is( $summary->{'positions_with_ambiguity'},     2, 'Both positions ambiguous' );
	is( $summary->{'positions_without_valid_data'}, 1, 'One missing position' );
	is( $summary->{'positions_with_variation'},     1, 'One legacy variable position' );
	is( $summary->{'mean_conservation'},            1, 'Only observed valid residue conserved' );
	is( $summary->{'mean_entropy'},                 0, 'Zero entropy among valid residues' );
	ok( !defined $summary->{'mean_diversity'}, 'Insufficient valid observations for diversity' );
	is( $summary->{'diversity_site_count'}, 0, 'No evaluable diversity positions' );
};
subtest 'Alignment without valid residues' => sub {
	my $sites = get_site_stats( [ { sequence => 'N-' }, { sequence => 'N-' } ] );
	$summary = get_alignment_summary($sites);
	is( $summary->{'positions_without_valid_data'}, 2, 'Both positions missing' );
	is( $summary->{'positions_with_gaps'},          1, 'One entirely gapped position' );
	is( $summary->{'positions_with_gap_variation'}, 0, 'No gap variation' );
	is( $summary->{'mean_coverage'},                0, 'No valid residue coverage' );
	foreach my $metric (qw(entropy conservation diversity)) {
		ok( !defined $summary->{"mean_$metric"}, "Mean $metric undefined" );
		is( $summary->{"${metric}_site_count"}, 0, "No evaluable $metric positions" );
	}
};
subtest 'Single allele alignment summary' => sub {
	my $sites = get_site_stats( [ { sequence => 'ACGT' } ] );
	$summary = get_alignment_summary($sites);
	is( $summary->{'sequence_count'},    1, 'One allele definition' );
	is( $summary->{'fully_conserved'},   4, 'Four fully conserved positions' );
	is( $summary->{'mean_entropy'},      0, 'Zero entropy' );
	is( $summary->{'mean_conservation'}, 1, 'Complete conservation' );
	ok( !defined $summary->{'mean_diversity'}, 'Pairwise diversity undefined for one allele' );
};
subtest 'Weighted protein alignment summary' => sub {
	my $records = [ { sequence => 'MA*X', weight => 3 }, { sequence => 'MVAX', weight => 1 } ];
	my $sites   = get_site_stats( $records, { data_type => 'peptide' } );
	$summary = get_alignment_summary( $sites, { data_type => 'peptide' } );
	is( $summary->{'sequence_count'},               4, 'Weighted allele count' );
	is( $summary->{'alignment_length'},             4, 'Four protein positions' );
	is( $summary->{'fully_conserved'},              1, 'One fully conserved position' );
	is( $summary->{'substitution_polymorphic'},     1, 'One amino acid substitution position' );
	is( $summary->{'positions_with_stops'},         1, 'One position with stops' );
	is( $summary->{'positions_with_ambiguity'},     1, 'One ambiguous position' );
	is( $summary->{'positions_without_valid_data'}, 1, 'One missing position' );
	is( $summary->{'entropy_site_count'},           3, 'Three entropy observations' );
	is( $summary->{'diversity_site_count'},         2, 'Two diversity observations' );
	cmp_ok( abs( $summary->{'mean_stop_proportion'} - 0.1875 ), '<', 1e-10, 'Correct weighted stop proportion' );
};
subtest 'Empty alignment summary' => sub {
	$summary = get_alignment_summary( [] );
	is( $summary->{'alignment_length'},         0, 'Empty alignment' );
	is( $summary->{'sequence_count'},           0, 'No sequences represented' );
	is( $summary->{'fully_conserved'},          0, 'No conserved positions' );
	is( $summary->{'substitution_polymorphic'}, 0, 'No substitutions' );
	foreach my $metric (qw(entropy conservation diversity coverage)) {
		ok( !defined $summary->{"mean_$metric"}, "Mean $metric undefined for empty alignment" );
		is( $summary->{"${metric}_site_count"}, 0, "No $metric observations" );
	}
};
subtest 'Invalid alignment summary arguments' => sub {
	eval { get_alignment_summary( {} ); };
	like( $@, qr/Expected[ ]an[ ]array[ ]reference/x, 'Invalid site statistics argument rejected' );
	eval { get_alignment_summary( [], { data_type => 'invalid' } ); };
	like( $@, qr/Invalid[ ]data[ ]type/x, 'Invalid data type rejected' );
};
subtest 'Consensus from precomputed site statistics' => sub {
	my $records = [ { sequence => 'ACGT-N' }, { sequence => 'GTGT-N' }, { sequence => 'ACGT-N' } ];
	my $sites   = get_site_stats($records);
	foreach my $mode (qw(majority iupac)) {
		my $options = {
			data_type => 'DNA',
			mode      => $mode
		};
		is(
			get_consensus_from_sites( $sites, $options ),
			get_consensus( $records, $options ),
			"Existing $mode consensus preserved"
		);
	}
	is( get_consensus_from_sites($sites),                        'ACGT-N', 'Correct majority consensus' );
	is( get_consensus_from_sites( $sites, { mode => 'iupac' } ), 'RYGT-N', 'Correct IUPAC consensus' );
	is( get_consensus_from_sites( [] ),                          q(),      'Empty consensus' );
};
done_testing;
