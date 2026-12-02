#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use BIGSdb::Plugins::LocusExplorer;
use BIGSdb::SequenceAnalysis qw(get_sequence_stats);
my $plugin = bless {}, 'BIGSdb::Plugins::LocusExplorer';
## no critic (Subroutines::ProtectPrivateSubs)
subtest 'Daily registration history' => sub {
	my $data = $plugin->_get_registration_data(
		[
			{ date_entered => '2024-02-28' },
			{ date_entered => '2024-03-01' },
			{ date_entered => '2024-03-01' }
		]
	);
	is_deeply(
		$data,
		[
			{ label => '2024-02-28', value => 1, count => 1 },
			{ label => '2024-02-29', value => 1, count => 0 },
			{ label => '2024-03-01', value => 3, count => 2 }
		],
		'Daily periods include leap day and empty intervals'
	);
};
subtest 'Monthly registration history' => sub {
	my $data =
	  $plugin->_get_registration_data( [ { date_entered => '2024-11-01' }, { date_entered => '2025-03-01' } ] );
	is_deeply(
		$data,
		[
			{ label => '2024-11', value => 1, count => 1 },
			{ label => '2024-12', value => 1, count => 0 },
			{ label => '2025-01', value => 1, count => 0 },
			{ label => '2025-02', value => 1, count => 0 },
			{ label => '2025-03', value => 2, count => 1 }
		],
		'Monthly periods span year boundary'
	);
};
subtest 'Yearly registration history' => sub {
	my $data =
	  $plugin->_get_registration_data( [ { date_entered => '2015-01-01' }, { date_entered => '2025-01-01' } ] );
	is( scalar @$data,          11,     'Eleven yearly periods' );
	is( $data->[0]->{'label'},  '2015', 'First period' );
	is( $data->[-1]->{'label'}, '2025', 'Final period' );
	is( $data->[-1]->{'value'}, 2,      'Final cumulative count' );
};
subtest 'GC histogram display' => sub {
	my $data = $plugin->_get_gc_histogram( { gc_counts => { 48 => 2, 50 => 3 } } );
	is_deeply(
		$data,
		[ { label => '48-49', value => 2 }, { label => '49-50', value => 0 }, { label => '50-51', value => 3 } ],
		'Empty GC interval retained'
	);
};
subtest 'Overview chart data' => sub {
	my $records = [
		{
			id           => '1',
			sequence     => 'ACGT',
			date_entered => '2025-01-01'
		},
		{
			id           => '2',
			sequence     => 'GGCC',
			date_entered => '2025-01-02'
		}
	];
	my $context = { locus_info => { data_type => 'DNA' } };
	my $stats   = get_sequence_stats(
		$records,
		{
			data_type              => 'DNA',
			include_sequence_stats => 1
		}
	);
	my $charts = $plugin->_get_overview_chart_data( $context, $records, $stats );
	is_deeply(
		[ map { $_->{'id'} } @$charts ],
		[ 'locus_gc_chart', 'locus_composition_chart', 'locus_registration_chart' ],
		'Fixed-length histogram omitted'
	);
	my $rows = $plugin->_get_overview_allele_rows( $records, $stats );
	is( scalar @$rows,   3,   'Header and two allele rows' );
	is( $rows->[1]->[0], '1', 'First allele identifier' );
	cmp_ok( $rows->[1]->[2], '==', 50,  'First allele GC percentage' );
	cmp_ok( $rows->[2]->[2], '==', 100, 'Second allele GC percentage' );
};
## use critic
done_testing;
