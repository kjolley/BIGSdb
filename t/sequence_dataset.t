#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use BIGSdb::SequenceDataset qw(group_sequence_records get_dataset_counts get_dataset_isolate_ids);
subtest 'Group identical sequences' => sub {
	my $dataset = group_sequence_records(
		[
			{ id => '1', sequence => 'ATGAAA' },
			{ id => '2', sequence => 'ATGAAA' },
			{ id => '3', sequence => 'ATGGAA' }
		]
	);
	is_deeply(
		$dataset->{'records'},
		[
			{
				id       => 'sequence_1',
				sequence => 'ATGAAA',
				weight   => 2
			},
			{
				id       => 'sequence_2',
				sequence => 'ATGGAA',
				weight   => 1
			},
		],
		'Identical sequences grouped with occurrence weights'
	);
	is_deeply(
		$dataset->{'membership'}->{'sequence_1'},
		[ { id => '1' }, { id => '2' } ],
		'Original identifiers retained'
	);
};
subtest 'Sequence case normalisation' => sub {
	my $dataset = group_sequence_records(
		[ { id => '1', sequence => 'ATGN' }, { id => '2', sequence => 'atgn' }, { id => '3', sequence => 'ATGA' } ] );
	is( scalar @{ $dataset->{'records'} },      2, 'Case differences do not create distinct sequences' );
	is( $dataset->{'records'}->[0]->{'weight'}, 2, 'Case-normalised sequence weight' );
};
subtest 'Preserve isolate provenance' => sub {
	my $dataset = group_sequence_records(
		[
			{
				id         => '1',
				isolate_id => 12,
				allele_id  => '10',
				source     => 'designation',
				sequence   => 'ATGAAA',
			},
			{
				id         => '2',
				isolate_id => 27,
				tag_id     => 1024,
				source     => 'seqbin',
				sequence   => 'ATGAAA'
			},
			{
				id         => '3',
				isolate_id => 27,
				tag_id     => 1025,
				source     => 'seqbin',
				sequence   => 'ATGGAA'
			}
		]
	);
	is_deeply(
		$dataset->{'membership'}->{'sequence_1'},
		[
			{
				id         => '1',
				isolate_id => 12,
				allele_id  => '10',
				source     => 'designation'
			},
			{
				id         => '2',
				isolate_id => 27,
				tag_id     => 1024,
				source     => 'seqbin'
			}
		],
		'Sequence source and provenance preserved'
	);
	is_deeply(
		get_dataset_counts($dataset),
		{
			distinct_sequences   => 2,
			sequence_occurrences => 3,
			isolate_count        => 2,
			source_counts        => {
				designation => 1,
				seqbin      => 2
			}
		},
		'Isolate and sequence occurrence counts distinguished'
	);
};
subtest 'Empty sequences' => sub {
	my $dataset = group_sequence_records(
		[ { id => '1', sequence => q(), source_counts => {} }, { id => '2', sequence => 'ATG', source_counts => {} } ]
	);
	is( scalar @{ $dataset->{'records'} },  1,            'Empty sequences excluded' );
	is( $dataset->{'records'}->[0]->{'id'}, 'sequence_1', 'Group identifiers remain consecutive' );
};
subtest 'Empty dataset' => sub {
	my $dataset = group_sequence_records( [] );
	is_deeply(
		get_dataset_counts($dataset),
		{
			distinct_sequences   => 0,
			sequence_occurrences => 0,
			isolate_count        => 0,
			source_counts        => {}
		},
		'Empty dataset handled'
	);
};
subtest 'Retrieve distinct represented isolates' => sub {
	my $membership = {
		sequence_1 => [ { isolate_id => 10 }, { isolate_id => 2 } ],
		sequence_2 => [ { isolate_id => 10 }, { isolate_id => 3 } ]
	};
	is_deeply(
		get_dataset_isolate_ids($membership),
		[ 2, 3, 10 ],
		'Isolate identifiers deduplicated and numerically sorted'
	);
};
done_testing;
