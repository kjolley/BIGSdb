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
				sequence   => 'ATGAAA'
			},
			{
				id         => '2',
				isolate_id => 27,
				allele_id  => '10',
				sequence   => 'ATGAAA'
			},
			{
				id         => '3',
				isolate_id => 27,
				allele_id  => '11',
				sequence   => 'ATGGAA'
			}
		]
	);
	is_deeply(
		$dataset->{'membership'}->{'sequence_1'},
		[ { id => '1', isolate_id => 12, allele_id => '10' }, { id => '2', isolate_id => 27, allele_id => '10' } ],
		'Isolate and allele provenance retained'
	);
	is_deeply(
		get_dataset_counts($dataset),
		{
			distinct_sequences   => 2,
			sequence_occurrences => 3,
			isolate_count        => 2
		},
		'Isolate and sequence occurrence counts distinguished'
	);
};
subtest 'Empty sequences' => sub {
	my $dataset = group_sequence_records(
		[ { id => '1', sequence => q() }, { id => '2', sequence => 'ATG' } ]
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
