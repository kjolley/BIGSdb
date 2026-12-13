#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use Log::Log4perl qw(:easy);
use BIGSdb::JobViewerPage;
use BIGSdb::Offline::RunJobs;
use BIGSdb::Offline::ServiceManager;
use BIGSdb::PluginManager;
use BIGSdb::JobsListPage;
## no critic (Modules::ProhibitMultiplePackages)
Log::Log4perl->easy_init($OFF);
{

	package MockServiceVisibilityJobManager;

	sub get_job {
		my ( $self, $job_id ) = @_;
		return $self->{'jobs'}->{$job_id};
	}

	sub get_job_params {
		my ( $self, $job_id ) = @_;
		$self->{'params_calls'}++;
		return {};
	}

	sub get_user_jobs {
		my ( $self, $instance, $username, $days ) = @_;
		$self->{'user_jobs_args'} = [ $instance, $username, $days ];
		return $self->{'user_jobs'} // [];
	}
}

sub make_job_manager {
	return bless {
		jobs => {
			'BIGSdb_12345' => {
				module => 'SequenceAlignment'
			},
			'BIGSdb_12346' => {
				module => 'SequenceAcquisition'
			},
			'BIGSdb_12347' => {
				module => 'ConventionalPlugin'
			},
			'BIGSdb_12348' => {
				module => 'UnknownModule'
			},
			'BIGSdb_12349' => {}
		}
	  },
	  'MockServiceVisibilityJobManager';
}

sub make_plugin_manager {
	return bless {
		attributes => {
			ConventionalPlugin => {
				name => 'Conventional plugin'
			}
		},
		serviceManager => BIGSdb::Offline::ServiceManager->new( {} )
	  },
	  'BIGSdb::PluginManager';
}
subtest 'Computational services excluded from conventional job viewer' => sub {
	my $page = bless {
		jobManager    => make_job_manager(),
		pluginManager => make_plugin_manager()
	  },
	  'BIGSdb::JobViewerPage';
	ok( $page->_is_internal_job('BIGSdb_12345'),  'Alignment job recognised as internal' );
	ok( $page->_is_internal_job('BIGSdb_12346'),  'Acquisition job recognised as internal' );
	ok( !$page->_is_internal_job('BIGSdb_12347'), 'Conventional plugin job remains viewable' );
	ok( !$page->_is_internal_job('BIGSdb_12348'), 'Unknown module is not classified as service' );
	ok( !$page->_is_internal_job('BIGSdb_12349'), 'Missing module handled' );
	ok( !$page->_is_internal_job('BIGSdb_99999'), 'Missing job handled' );
};
subtest 'Service job visibility independent of implementation availability' => sub {
	my $plugin_manager = make_plugin_manager();
	my $page           = bless {
		jobManager    => make_job_manager(),
		pluginManager => $plugin_manager
	  },
	  'BIGSdb::JobViewerPage';
	{
		no warnings 'redefine';
		local *BIGSdb::Offline::ServiceManager::_load_service = sub {
			die 'Service implementation must not be loaded';
		};
		ok( $page->_is_internal_job('BIGSdb_12345'), 'Alignment remains internal without loading implementation' );
		ok( $page->_is_internal_job('BIGSdb_12346'), 'Acquisition remains internal without loading implementation' );
	}
};
subtest 'Computational services do not generate completion notifications' => sub {
	my $job_manager = make_job_manager();
	my $runner      = bless {
		jobManager     => $job_manager,
		pluginManager  => make_plugin_manager(),
		serviceManager => BIGSdb::Offline::ServiceManager->new( {} )
	  },
	  'BIGSdb::Offline::RunJobs';
	$runner->_notify_user('BIGSdb_12345');
	$runner->_notify_user('BIGSdb_12346');
	is( $job_manager->{'params_calls'} // 0, 0, 'Service jobs bypass notification processing' );
};
subtest 'Conventional job notification processing retained' => sub {
	my $job_manager = make_job_manager();
	my $runner      = bless {
		config => {
			smtp_server => 'localhost'
		},
		jobManager     => $job_manager,
		pluginManager  => make_plugin_manager(),
		serviceManager => BIGSdb::Offline::ServiceManager->new( {} )
	  },
	  'BIGSdb::Offline::RunJobs';
	ok( $runner->{'config'}->{'smtp_server'}, 'SMTP server configured' );
	ok(
		!$runner->{'serviceManager'}->is_service('ConventionalPlugin'),
		'Conventional plugin is not a computational service'
	);
	$runner->_notify_user('BIGSdb_12347');
	is( $job_manager->{'params_calls'}, 1, 'Conventional job notification parameters retrieved' );
};
subtest 'Computational services excluded from user job list' => sub {
	my $job_manager = make_job_manager();
	$job_manager->{'user_jobs'} = [
		{
			id     => 'BIGSdb_12345',
			module => 'SequenceAlignment'
		},
		{
			id     => 'BIGSdb_12346',
			module => 'SequenceAcquisition'
		},
		{
			id     => 'BIGSdb_12347',
			module => 'ConventionalPlugin'
		},
		{
			id     => 'BIGSdb_12348',
			module => 'UnknownModule'
		}
	];
	my $page = bless {
		jobManager    => $job_manager,
		pluginManager => make_plugin_manager(),
		instance      => 'test_db',
		username      => 'test_user'
	  },
	  'BIGSdb::JobsListPage';
	my $jobs = $page->_get_visible_jobs(7);
	is_deeply( [ map { $_->{'id'} } @$jobs ], [qw(BIGSdb_12347 BIGSdb_12348)], 'Only non-service jobs returned' );
	is_deeply(
		$job_manager->{'user_jobs_args'},
		[ 'test_db', 'test_user', 7 ],
		'Original job selection parameters retained'
	);
	is( scalar @{ $job_manager->{'user_jobs'} }, 4, 'Original job list unchanged' );
};
subtest 'User job list containing only computational services' => sub {
	my $job_manager = make_job_manager();
	$job_manager->{'user_jobs'} = [ { module => 'SequenceAlignment' }, { module => 'SequenceAcquisition' } ];
	my $page = bless {
		jobManager    => $job_manager,
		pluginManager => make_plugin_manager(),
		instance      => 'test_db',
		username      => 'test_user'
	  },
	  'BIGSdb::JobsListPage';
	is_deeply( $page->_get_visible_jobs(7), [], 'No computational jobs displayed' );
};
subtest 'Empty user job list' => sub {
	my $page = bless {
		jobManager    => make_job_manager(),
		pluginManager => make_plugin_manager(),
		instance      => 'test_db',
		username      => 'test_user'
	  },
	  'BIGSdb::JobsListPage';
	is_deeply( $page->_get_visible_jobs(7), [], 'Empty job list handled' );
};
done_testing;
