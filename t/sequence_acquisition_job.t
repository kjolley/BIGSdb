#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use Log::Log4perl qw(:easy);
use BIGSdb::Plugins::SequenceAcquisition;
Log::Log4perl->easy_init($OFF);
{

	package MockAcquisitionJobManager;

	sub get_job_data {
		my ( $self, $job_id, $key ) = @_;
		return $self->{'data'}->{$job_id}->{$key};
	}

	sub update_job_status {
		my ( $self, $job_id, $status ) = @_;
		push @{ $self->{'updates'} }, {%$status};
		return;
	}

	sub set_job_data_batch {
		my ( $self, $job_id, $data ) = @_;
		$self->{'batch_calls'}++;
		foreach my $key ( keys %$data ) {
			$self->{'data'}->{$job_id}->{$key} = $data->{$key};
		}
		return;
	}
}
{

	package MockAcquisitionDatastore;

	sub get_locus_list {
		my ( $self, $options ) = @_;
		$self->{'requested_set'} = $options->{'set_id'};
		return ( $self->{'loci'}, {} );
	}

	sub get_locus_info {
		my ( $self, $locus ) = @_;
		return $self->{'locus_info'}->{$locus};
	}
}
{

	package MockAcquisitionProvider;

	sub get_dataset {
		my ( $self, $locus, $ids, $options ) = @_;
		$self->{'calls'}++;
		$self->{'locus'}   = $locus;
		$self->{'ids'}     = [@$ids];
		$self->{'options'} = {%$options};
		return $self->{'dataset'};
	}
}
{

	package MockSequenceAcquisition;
	use parent qw(BIGSdb::Plugins::SequenceAcquisition);

	sub _get_dataset_provider {
		my ($self) = @_;
		return $self->{'provider'};
	}
}
my $job_id = 'BIGSdb_12345';

sub make_dataset {
	return {
		locus     => 'test_locus',
		data_type => 'DNA',
		records   => [
			{
				id       => 'sequence_1',
				sequence => 'ATGAAA',
				weight   => 2
			}
		],
		membership => {
			sequence_1 => [
				{
					isolate_id => 1,
					source     => 'designation',
					allele_id  => '1'
				},
				{
					isolate_id => 2,
					source     => 'seqbin',
					tag_id     => 101
				}
			]
		},
		counts => {
			isolate_count        => 2,
			sequence_occurrences => 2,
			distinct_sequences   => 1
		},
		options => {
			source              => 'designation',
			exclude_incompletes => 1
		},
		selected_isolate_count => 3,
		excluded_isolate_count => 1
	};
}

sub make_plugin {
	my $manager = bless {
		data => {
			$job_id => {
				isolate_ids => [ 1, 2, 3 ]
			}
		},
		updates     => [],
		batch_calls => 0
	  },
	  'MockAcquisitionJobManager';
	my $datastore = bless {
		loci       => ['test_locus'],
		locus_info => {
			test_locus => { data_type => 'DNA' }
		}
	  },
	  'MockAcquisitionDatastore';
	my $provider = bless {
		dataset => make_dataset(),
		calls   => 0
	  },
	  'MockAcquisitionProvider';
	my $plugin = bless {
		jobManager    => $manager,
		datastore     => $datastore,
		provider      => $provider,
		contigManager => {},
		system        => {
			dbtype => 'isolates',
			view   => 'accessible_isolates'
		}
	  },
	  'MockSequenceAcquisition';
	return ( $plugin, $manager, $provider );
}

sub make_params {
	return {
		locus               => 'test_locus',
		set_id              => 2,
		source              => 'designation',
		exclude_incompletes => 1
	};
}
subtest 'Internal acquisition service attributes' => sub {
	my ($plugin) = make_plugin();
	my $attributes = $plugin->get_attributes;
	ok( $attributes->{'internal_job'}, 'Internal computational service' );
	is( $attributes->{'dbtype'},   'isolates',     'Isolate databases only' );
	is( $attributes->{'requires'}, 'offline_jobs', 'No aligner dependency' );
};
subtest 'Successful sequence acquisition' => sub {
	my ( $plugin, $manager, $provider ) = make_plugin();
	$plugin->run_job( $job_id, make_params() );
	is( $provider->{'calls'}, 1,            'Dataset acquired once' );
	is( $provider->{'locus'}, 'test_locus', 'Correct locus requested' );
	is_deeply( $provider->{'ids'}, [ 1, 2, 3 ], 'Submitted selection retained' );
	is_deeply(
		$provider->{'options'},
		{
			source              => 'designation',
			exclude_incompletes => 1
		},
		'Acquisition options retained'
	);
	my $data = $manager->{'data'}->{$job_id};
	is_deeply( $data->{'input'}, $provider->{'dataset'}->{'records'}, 'Grouped sequence records and weights saved' );
	is_deeply( $data->{'membership'},  $provider->{'dataset'}->{'membership'}, 'Complete provenance saved' );
	is_deeply( $data->{'isolate_ids'}, [ 1, 2, 3 ], 'Original selection including excluded isolates retained' );
	is( $data->{'dataset_metadata'}->{'selected_isolate_count'}, 3, 'Selected isolate count saved' );
	is( $data->{'dataset_metadata'}->{'excluded_isolate_count'}, 1, 'Excluded isolate count saved' );
	is_deeply(
		$data->{'dataset_metadata'}->{'counts'},
		$provider->{'dataset'}->{'counts'},
		'Acquisition counts retained'
	);
	is_deeply(
		$data->{'dataset_metadata'}->{'options'},
		$provider->{'dataset'}->{'options'},
		'Acquisition metadata retains options'
	);
	is( $manager->{'batch_calls'},                 1, 'Resources saved in one batch' );
	is( $plugin->{'datastore'}->{'requested_set'}, 2, 'Locus checked in requested set' );
	is_deeply(
		[ map { $_->{'stage'} } @{ $manager->{'updates'} } ],
		[ 'Preparing isolate selection', 'Retrieving isolate sequences', 'Saving acquired dataset' ],
		'Acquisition progress stages reported'
	);
};
subtest 'Tagged sequence preference' => sub {
	my ( $plugin, undef, $provider ) = make_plugin();
	my $params = make_params();
	$params->{'source'}              = 'seqbin';
	$params->{'exclude_incompletes'} = 0;
	$plugin->run_job( $job_id, $params );
	is_deeply(
		$provider->{'options'},
		{
			source              => 'seqbin',
			exclude_incompletes => 0
		},
		'Tagged sequence preference and incomplete option passed through'
	);
};
subtest 'No available sequences is a valid result' => sub {
	my ( $plugin, $manager, $provider ) = make_plugin();
	$provider->{'dataset'}->{'records'}    = [];
	$provider->{'dataset'}->{'membership'} = {};
	$provider->{'dataset'}->{'counts'}     = {
		isolate_count        => 0,
		sequence_occurrences => 0,
		distinct_sequences   => 0
	};
	$provider->{'dataset'}->{'excluded_isolate_count'} = 3;
	$plugin->run_job( $job_id, make_params() );
	is_deeply( $manager->{'data'}->{$job_id}->{'input'}, [], 'Empty sequence dataset saved' );
	is( $manager->{'batch_calls'}, 1, 'Empty dataset saved successfully' );
};
subtest 'Acquisition failure does not publish results' => sub {
	my ( $plugin, $manager, $provider ) = make_plugin();
	$provider->{'dataset'} = { error => 'One or more selected isolates are unavailable.' };
	my $success = eval {
		$plugin->run_job( $job_id, make_params() );
		1;
	};
	ok( !$success, 'Acquisition failure propagated' );
	isa_ok( $@, 'BIGSdb::Exception::Plugin' );
	is( $manager->{'batch_calls'}, 0, 'No result resources published' );
	ok( !exists $manager->{'data'}->{$job_id}->{'input'}, 'No sequence resource available' );
};
subtest 'Invalid acquisition requests' => sub {
	my @cases = (
		{
			name   => 'Invalid source',
			params => { source => 'invalid' }
		},
		{
			name   => 'Invalid incomplete option',
			params => { exclude_incompletes => 2 }
		},
		{
			name   => 'Unavailable locus',
			params => { locus => 'unavailable' }
		},
		{
			name   => 'Missing locus',
			params => { locus => undef }
		}
	);
	foreach my $case (@cases) {
		my ( $plugin, $manager, $provider ) = make_plugin();
		my $params  = { %{ make_params() }, %{ $case->{'params'} } };
		my $success = eval {
			$plugin->run_job( $job_id, $params );
			1;
		};
		ok( !$success, "$case->{'name'} rejected" );
		isa_ok( $@, 'BIGSdb::Exception::Plugin' );
		is( $provider->{'calls'},      0, 'No sequence acquisition attempted' );
		is( $manager->{'batch_calls'}, 0, 'No results saved' );
	}
};
subtest 'Missing or empty isolate selection' => sub {
	foreach my $ids ( undef, [], 'invalid' ) {
		my ( $plugin, $manager, $provider ) = make_plugin();
		$manager->{'data'}->{$job_id}->{'isolate_ids'} = $ids;
		my $success = eval {
			$plugin->run_job( $job_id, make_params() );
			1;
		};
		ok( !$success, 'Invalid selection rejected' );
		isa_ok( $@, 'BIGSdb::Exception::Plugin' );
		is( $provider->{'calls'}, 0, 'No acquisition attempted' );
	}
};
subtest 'Sequence definition database rejected' => sub {
	my ( $plugin, $manager, $provider ) = make_plugin();
	$plugin->{'system'}->{'dbtype'} = 'sequences';
	my $success = eval {
		$plugin->run_job( $job_id, make_params() );
		1;
	};
	ok( !$success, 'Incorrect database type rejected' );
	isa_ok( $@, 'BIGSdb::Exception::Plugin' );
	is( $provider->{'calls'}, 0, 'No acquisition attempted' );
};
subtest 'Missing contig manager for nucleotide locus' => sub {
	my ( $plugin, $manager, $provider ) = make_plugin();
	delete $plugin->{'contigManager'};
	my $success = eval {
		$plugin->run_job( $job_id, make_params() );
		1;
	};
	ok( !$success, 'Missing contig manager rejected' );
	isa_ok( $@, 'BIGSdb::Exception::Plugin' );
	is( $provider->{'calls'}, 0, 'No incomplete acquisition attempted' );
};
subtest 'Peptide acquisition without contig manager' => sub {
	my ( $plugin, $manager, $provider ) = make_plugin();
	delete $plugin->{'contigManager'};
	$plugin->{'datastore'}->{'locus_info'}->{'test_locus'}->{'data_type'} = 'peptide';
	$provider->{'dataset'}->{'data_type'}                                 = 'peptide';
	$provider->{'dataset'}->{'records'}->[0]->{'sequence'}                = 'MK';
	$plugin->run_job( $job_id, make_params() );
	is( $provider->{'calls'},                                               1,         'Peptide dataset acquired' );
	is( $manager->{'data'}->{$job_id}->{'dataset_metadata'}->{'data_type'}, 'peptide', 'Peptide data type retained' );
};
subtest 'Tagged peptide acquisition rejected' => sub {
	my ( $plugin, $manager, $provider ) = make_plugin();
	$plugin->{'datastore'}->{'locus_info'}->{'test_locus'}->{'data_type'} = 'peptide';
	my $params = make_params();
	$params->{'source'} = 'seqbin';
	my $success = eval {
		$plugin->run_job( $job_id, $params );
		1;
	};
	ok( !$success, 'Invalid peptide source rejected' );
	isa_ok( $@, 'BIGSdb::Exception::Plugin' );
	is( $provider->{'calls'}, 0, 'No acquisition attempted' );
};
done_testing;
