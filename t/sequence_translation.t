#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use Storable                 qw(dclone);
use BIGSdb::SequenceAnalysis qw(
  translate_records
  group_identical_sequences
  get_site_stats
);
subtest 'Standard translation' => sub {
	my $records  = [ { id => '1', sequence => 'ATGAAAGCTTAA' } ];
	my $original = dclone($records);
	my $result   = translate_records($records);
	is( $result->[0]->{'sequence'}, 'MKA', 'Correct protein sequence' );
	is_deeply(
		$result->[0]->{'translation_stats'},
		{
			nucleotide_length => 12,
			coding_length     => 12,
			protein_length    => 3,
			orf               => 1,
			translation_table => 11,
			terminal_stop     => 1,
			internal_stops    => 0,
			ambiguous_count   => 0,
			incomplete_codon  => 0
		},
		'Correct translation statistics'
	);
	is_deeply( $records, $original, 'Input records unchanged' );
};
subtest 'Lowercase sequence' => sub {
	my $result = translate_records( [ { id => '1', sequence => 'atgaaagct' } ] );
	is( $result->[0]->{'sequence'}, 'MKA', 'Case normalised' );
};
subtest 'Reading frames' => sub {
	my @examples = (
		[ 1, 'ATGAAA',   'MK' ],
		[ 2, 'AATGAAA',  'MK' ],
		[ 3, 'AAATGAAA', 'MK' ],
		[ 4, 'TTTCAT',   'MK' ],
		[ 5, 'TTTCATT',  'MK' ],
		[ 6, 'TTTCATTT', 'MK' ]
	);
	foreach my $example (@examples) {
		my ( $orf, $sequence, $expected ) = @$example;
		my $result = translate_records( [ { id => '1', sequence => $sequence } ], { orf => $orf } );
		is( $result->[0]->{'sequence'}, $expected, "Correct translation of ORF $orf" );
	}
};
subtest 'Internal stop codons' => sub {
	my $result = translate_records( [ { id => '1', sequence => 'ATGTAAGCTTAA' } ] );
	is( $result->[0]->{'sequence'}, 'M*A', 'Internal stop retained' );
	my $stats = $result->[0]->{'translation_stats'};
	is( $stats->{'internal_stops'}, 1, 'Internal stop counted' );
	is( $stats->{'terminal_stop'},  1, 'Terminal stop recorded' );
};
subtest 'Multiple terminal stop codons' => sub {
	my $result = translate_records( [ { id => '1', sequence => 'ATGTAATAA' } ] );
	is( $result->[0]->{'sequence'},                              'M*', 'Only one terminal stop removed' );
	is( $result->[0]->{'translation_stats'}->{'internal_stops'}, 1,    'Additional stop retained' );
};
subtest 'Ambiguous codon' => sub {
	my $result = translate_records( [ { id => '1', sequence => 'ATGNNN' } ] );
	is( $result->[0]->{'sequence'},                               'MX', 'Unknown amino acid retained' );
	is( $result->[0]->{'translation_stats'}->{'ambiguous_count'}, 1,    'Ambiguous residue counted' );
};
subtest 'Unambiguous translation of degenerate codon' => sub {
	my $result = translate_records( [ { id => '1', sequence => 'ATGGCN' } ] );
	is( $result->[0]->{'sequence'}, 'MA', 'Degenerate alanine codon translated' );
};
subtest 'Incomplete terminal codon' => sub {
	my $result = translate_records( [ { id => '1', sequence => 'ATGAAAG' } ] );
	is( $result->[0]->{'sequence'},                                'MK', 'Incomplete codon excluded' );
	is( $result->[0]->{'translation_stats'}->{'incomplete_codon'}, 1,    'Incomplete codon length recorded' );
};
subtest 'Alternative translation table' => sub {
	my $records     = [ { id => '1', sequence => 'ATGTGA' } ];
	my $standard    = translate_records( $records, { translation_table => 1 } );
	my $alternative = translate_records( $records, { translation_table => 4 } );
	is( $standard->[0]->{'sequence'},    'M',  'Standard TGA stop' );
	is( $alternative->[0]->{'sequence'}, 'MW', 'Alternative TGA tryptophan' );
};
subtest 'Alternative initiation codon' => sub {
	my $result = translate_records( [ { id => '1', sequence => 'GTGAAA' } ], { translation_table => 11 } );
	is( $result->[0]->{'sequence'}, 'VK', 'No automatic initiation conversion' );
};
subtest 'Preserve record attributes' => sub {
	my $result = translate_records(
		[
			{
				id       => 'allele-A',
				sequence => 'ATGAAA',
				weight   => 5,
				label    => 'Example'
			}
		]
	);
	is( $result->[0]->{'id'},     'allele-A', 'Identifier preserved' );
	is( $result->[0]->{'weight'}, 5,          'Weight preserved' );
	is( $result->[0]->{'label'},  'Example',  'Additional attribute preserved' );
};
subtest 'Short sequence' => sub {
	my $result = translate_records( [ { id => '1', sequence => 'AT' } ] );
	is( $result->[0]->{'sequence'},                                q(), 'No complete codons' );
	is( $result->[0]->{'translation_stats'}->{'incomplete_codon'}, 2,   'Incomplete codon recorded' );
};
subtest 'Empty input' => sub {
	is_deeply( translate_records( [] ),         [], 'Empty translation result' );
	is_deeply( group_identical_sequences( [] ), [], 'Empty grouping result' );
};
subtest 'Invalid reading frame' => sub {
	eval { translate_records( [ { id => '1', sequence => 'ATG' } ], { orf => 7 } ); };
	like( $@, qr/Invalid[ ]reading[ ]frame/x, 'Invalid frame rejected' );
};
subtest 'Reject gapped nucleotide sequence' => sub {
	eval { translate_records( [ { id => '1', sequence => 'ATG-AAA' } ] ); };
	like( $@, qr/Invalid[ ]nucleotide[ ]sequence/x, 'Gapped input rejected' );
};
subtest 'Identical protein grouping' => sub {
	my $records = [
		{ id => '1', sequence => 'MKA' },
		{ id => '2', sequence => 'MKA' },
		{ id => '3', sequence => 'MKA' },
		{ id => '4', sequence => 'MKV' }
	];
	my $original = dclone($records);
	my $groups   = group_identical_sequences($records);
	is_deeply(
		$groups,
		[
			{
				id         => 'protein_1',
				sequence   => 'MKA',
				weight     => 3,
				allele_ids => [ '1', '2', '3' ]
			},
			{
				id         => 'protein_2',
				sequence   => 'MKV',
				weight     => 1,
				allele_ids => ['4']
			}
		],
		'Correct protein grouping'
	);
	is_deeply( $records, $original, 'Grouping does not modify input' );
};
subtest 'Weighted protein grouping' => sub {
	my $groups = group_identical_sequences(
		[
			{ id => 'A', sequence => 'MKA', weight => 10 },
			{ id => 'B', sequence => 'MKA', weight => 5 },
			{ id => 'C', sequence => 'MKV', weight => 3 }
		]
	);
	is( $groups->[0]->{'weight'}, 15, 'Identical sequence weights combined' );
	is( $groups->[1]->{'weight'}, 3,  'Other sequence weight retained' );
	is_deeply( $groups->[0]->{'allele_ids'}, [ 'A', 'B' ], 'Group membership preserved' );
};
subtest 'Deterministic group ordering' => sub {
	my $groups = group_identical_sequences( [ { id => '1', sequence => 'MKV' }, { id => '2', sequence => 'MKA' } ] );
	is( $groups->[0]->{'sequence'}, 'MKA',       'Sequence used to resolve weight tie' );
	is( $groups->[0]->{'id'},       'protein_1', 'Deterministic identifier' );
};
subtest 'Weighted protein statistics' => sub {
	my $groups = group_identical_sequences(
		[
			{ id => '1', sequence => 'MKA' },
			{ id => '2', sequence => 'MKA' },
			{ id => '3', sequence => 'MKA' },
			{ id => '4', sequence => 'MKV' }
		]
	);
	my $sites = get_site_stats( $groups, { data_type => 'peptide' } );
	is( $sites->[2]->{'sequence_count'}, 4,    'Four allele definitions' );
	is( $sites->[2]->{'conservation'},   0.75, 'Allele-weighted conservation' );
	is( $sites->[2]->{'diversity'},      0.5,  'Allele-weighted diversity' );
	my $unique_groups = [ map { +{ %$_, weight => 1 } } @$groups ];
	my $unique_sites  = get_site_stats( $unique_groups, { data_type => 'peptide' } );
	is( $unique_sites->[2]->{'sequence_count'}, 2,   'Two unique proteins' );
	is( $unique_sites->[2]->{'conservation'},   0.5, 'Unique protein conservation' );
	is( $unique_sites->[2]->{'diversity'},      1,   'Unique protein diversity' );
};
done_testing;
