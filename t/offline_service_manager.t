#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use Log::Log4perl qw(:easy);
use BIGSdb::Offline::Service;
use BIGSdb::Offline::ServiceManager;
use BIGSdb::PluginManager;
## no critic (Modules::ProhibitMultiplePackages)
Log::Log4perl->easy_init($OFF);
{

	package TestOfflineService;
	use parent qw(BIGSdb::Offline::Service);

	sub get_attributes {
		return {
			name     => 'Test computational service',
			version  => '1.0.0',
			requires => 'aligner,offline_jobs'
		};
	}

	sub run_job {
		my ( $self, $job_id, $params ) = @_;
		$self->{'executed_job'} = $job_id;
		$self->{'job_params'}   = $params;
		return;
	}
}
{

	package TestDependentService;
	use parent qw(BIGSdb::Offline::Service);

	sub get_attributes {
		return { requires => 'TestService' };
	}

	sub run_job {
		return;
	}
}
{

	package TestCircularServiceA;
	use parent qw(BIGSdb::Offline::Service);

	sub get_attributes {
		return { requires => 'CircularServiceB' };
	}

	sub run_job {
		return;
	}
}
{

	package TestCircularServiceB;
	use parent qw(BIGSdb::Offline::Service);

	sub get_attributes {
		return { requires => 'CircularServiceA' };
	}

	sub run_job {
		return;
	}
}
{

	package TestIndependentService;
	use parent qw(BIGSdb::Offline::Service);

	sub run_job {
		return;
	}
}
{

	package TestInvalidService;

	sub get_attributes {
		return {};
	}

	sub run_job {
		return;
	}
}
{

	package TestOfflineServiceManager;
	use parent qw(BIGSdb::Offline::ServiceManager);

	sub _get_registry {
		return {
			TestService        => 'TestOfflineService',
			DependentService   => 'TestDependentService',
			IndependentService => 'TestIndependentService',
			CircularServiceA   => 'TestCircularServiceA',
			CircularServiceB   => 'TestCircularServiceB',
			InvalidService     => 'TestInvalidService',
			MissingService     => 'TestMissingOfflineService'
		};
	}
}

#These test classes are defined above rather than in separate files.
## no critic (Variables::RequireLocalizedPunctuationVars)
$INC{'TestOfflineService.pm'}     = __FILE__;
$INC{'TestDependentService.pm'}   = __FILE__;
$INC{'TestIndependentService.pm'} = __FILE__;
$INC{'TestCircularServiceA.pm'}   = __FILE__;
$INC{'TestCircularServiceB.pm'}   = __FILE__;
$INC{'TestInvalidService.pm'}     = __FILE__;
## use critic
sub make_service_manager {
	my ($context) = @_;
	$context //= {};
	return TestOfflineServiceManager->new($context);
}

sub make_plugin_manager {
	my ($config) = @_;
	$config //= {};
	return bless {
		config         => $config,
		serviceManager => make_service_manager( { config => $config } )
	  },
	  'BIGSdb::PluginManager';
}
subtest 'Production computational services registered' => sub {
	my $manager = BIGSdb::Offline::ServiceManager->new( {} );
	foreach my $name (qw(SequenceAlignment SequenceAcquisition)) {
		ok( $manager->is_service($name), "$name registered" );
		my $service = $manager->get_service($name);
		isa_ok( $service, "BIGSdb::Offline::Services::$name" );
		isa_ok( $service, 'BIGSdb::Offline::Service' );
		ok( !$service->isa('BIGSdb::Plugin'), "$name does not inherit from Plugin" );
	}
	ok( !$manager->is_service('LocusExplorer'), 'Locus Explorer remains a conventional plugin' );
	ok( !$manager->is_service('BIGSdb::Offline::Services::SequenceAlignment'),
		'Package name is not a logical service identifier' );
};
subtest 'Production service dependency resolution' => sub {
	my $config = {
		aligner => 'mafft',
		jobs_db => 'bigsdb_jobs'
	};
	my $manager = bless {
		config         => $config,
		serviceManager => BIGSdb::Offline::ServiceManager->new( { config => $config } )
	  },
	  'BIGSdb::PluginManager';
	ok( $manager->has_required_items('SequenceAlignment'),   'Alignment service available' );
	ok( $manager->has_required_items('SequenceAcquisition'), 'Acquisition service available' );
	ok( $manager->has_required_items('SequenceAlignment,SequenceAcquisition'),
		'Combined Locus Explorer requirements satisfied' );
	delete $config->{'aligner'};
	ok( !$manager->has_required_items('SequenceAlignment'),  'Alignment unavailable without aligner' );
	ok( $manager->has_required_items('SequenceAcquisition'), 'Acquisition remains available without aligner' );
	ok( !$manager->has_required_items('SequenceAlignment,SequenceAcquisition'),
		'Combined requirements not satisfied without aligner' );
	$config->{'aligner'} = 'mafft';
	delete $config->{'jobs_db'};

	foreach my $name (qw(SequenceAlignment SequenceAcquisition)) {
		ok( !$manager->has_required_items($name), "$name unavailable without jobs database" );
	}
};
subtest 'Plugin and service identities are distinct' => sub {
	my $manager = bless {
		attributes => {
			LocusExplorer => {
				name => 'Locus Explorer'
			}
		},
		serviceManager => BIGSdb::Offline::ServiceManager->new( {} )
	  },
	  'BIGSdb::PluginManager';
	ok( $manager->is_plugin('LocusExplorer'),   'Locus Explorer recognised as plugin' );
	ok( !$manager->is_service('LocusExplorer'), 'Locus Explorer is not a service' );
	foreach my $name (qw(SequenceAlignment SequenceAcquisition)) {
		ok( $manager->is_service($name), "$name recognised as service" );
		ok( !$manager->is_plugin($name), "$name not recognised as web plugin" );
	}
	is_deeply( [ sort keys %{ $manager->get_installed_plugins } ],
		['LocusExplorer'], 'Service identities excluded from installed plugin catalogue' );
};
subtest 'Registered service discovery' => sub {
	my $manager = make_service_manager();
	ok( $manager->is_service('TestService'),         'Registered service recognised' );
	ok( !$manager->is_service('UnknownService'),     'Unknown service rejected' );
	ok( !$manager->is_service(undef),                'Undefined service rejected' );
	ok( !$manager->is_service(q()),                  'Empty service rejected' );
	ok( !$manager->is_service('TestOfflineService'), 'Implementation package is not a logical service identifier' );
};
subtest 'Service attributes' => sub {
	my $manager = make_service_manager();
	is_deeply(
		$manager->get_service_attributes('TestService'),
		{
			name     => 'Test computational service',
			version  => '1.0.0',
			requires => 'aligner,offline_jobs'
		},
		'Service attributes retrieved'
	);
	ok( !defined $manager->get_service_attributes('UnknownService'), 'Unknown service has no attributes' );
};
subtest 'Service module availability' => sub {
	my $manager = make_service_manager();
	ok(
		$manager->is_available( 'TestService', sub { return 1 } ),
		'Installed service with satisfied requirements available'
	);
	ok(
		!$manager->is_available( 'TestService', sub { return 0 } ),
		'Service with unsatisfied requirements unavailable'
	);
	ok( !$manager->is_available('TestService'),       'Requirements cannot be silently ignored' );
	ok( $manager->is_available('IndependentService'), 'Service without requirements available' );
	ok( !$manager->is_available('MissingService'),    'Missing implementation unavailable' );
	ok( !$manager->is_available('InvalidService'),    'Implementation must inherit from service base class' );
};
subtest 'Service requirements passed to dependency checker' => sub {
	my $manager = make_service_manager();
	my $requires;
	ok(
		$manager->is_available(
			'TestService',
			sub {
				($requires) = @_;
				return 1;
			}
		),
		'Service available'
	);
	is( $requires, 'aligner,offline_jobs', 'Complete requirement string passed to checker' );
};
subtest 'Service instantiation and execution' => sub {
	my $system = {
		dbtype => 'isolates',
		view   => 'temp_view',
		set_id => 2
	};
	my $datastore   = {};
	my $job_manager = {};
	my $manager     = make_service_manager(
		{
			system     => $system,
			datastore  => $datastore,
			jobManager => $job_manager,
			username   => 'test_user'
		}
	);
	my $service = $manager->get_service('TestService');
	isa_ok( $service, 'BIGSdb::Offline::Service' );
	isa_ok( $service, 'TestOfflineService' );
	is( $service->{'system'},     $system,      'System reference retained' );
	is( $service->{'datastore'},  $datastore,   'Datastore reference retained' );
	is( $service->{'jobManager'}, $job_manager, 'Job manager reference retained' );
	is( $service->{'username'},   'test_user',  'Worker username retained' );
	my $params = { locus => 'test_locus' };
	$service->run_job( 'BIGSdb_12345', $params );
	is( $service->{'executed_job'}, 'BIGSdb_12345', 'Job identifier passed' );
	is_deeply( $service->{'job_params'}, $params, 'Job parameters passed' );
	my $second = $manager->get_service('TestService');
	isnt( $second, $service, 'Fresh service instance created' );
	ok( !exists $second->{'executed_job'}, 'Execution state not shared between instances' );
};
subtest 'Effective worker visibility context retained' => sub {
	my $system = {
		dbtype => 'isolates',
		view   => 'isolates'
	};
	my $manager = make_service_manager( { system => $system } );
	$system->{'view'}   = 'temp_view';
	$system->{'set_id'} = 3;
	my $service = $manager->get_service('TestService');
	is( $service->{'system'}->{'view'},   'temp_view', 'Effective accessible view retained' );
	is( $service->{'system'}->{'set_id'}, 3,           'Effective set retained' );
};
subtest 'Unavailable service cannot be instantiated' => sub {
	my $manager = make_service_manager();
	foreach my $name (qw(UnknownService MissingService InvalidService)) {
		my $success = eval {
			$manager->get_service($name);
			1;
		};
		ok( !$success, "$name cannot be instantiated" );
		isa_ok( $@, 'BIGSdb::Exception::Plugin::Invalid' );
	}
};
subtest 'Conventional configuration requirements unchanged' => sub {
	my $manager = make_plugin_manager(
		{
			aligner => 'mafft',
			jobs_db => 'bigsdb_jobs'
		}
	);
	ok( $manager->has_required_items('aligner,offline_jobs'), 'Existing configuration requirements satisfied' );
	ok( $manager->has_required_items(undef),                  'No requirements accepted' );
	ok( !$manager->has_required_items('emboss'),              'Missing conventional dependency rejected' );
	ok( $manager->has_required_items('pk_scheme'),            'Non-configuration requirement left to existing checks' );
};
subtest 'Plugin service requirements' => sub {
	my $manager = make_plugin_manager(
		{
			aligner => 'mafft',
			jobs_db => 'bigsdb_jobs'
		}
	);
	ok( $manager->has_required_items('TestService'),                    'Service dependencies satisfied' );
	ok( $manager->has_required_items('TestService,IndependentService'), 'Multiple services supported' );
	ok(
		$manager->has_required_items('TestService,offline_jobs'),
		'Mixed service and configuration requirements supported'
	);
	ok( !$manager->has_required_items('TestService,emboss'), 'Additional missing configuration dependency rejected' );
};
subtest 'Missing service configuration dependencies' => sub {
	foreach my $missing (qw(aligner jobs_db)) {
		my $config = {
			aligner => 'mafft',
			jobs_db => 'bigsdb_jobs'
		};
		delete $config->{$missing};
		my $manager = make_plugin_manager($config);
		ok( !$manager->has_required_items('TestService'), "Service unavailable without $missing" );
	}
};
subtest 'Unavailable registered service prevents plugin availability' => sub {
	my $manager = make_plugin_manager( {} );
	ok( !$manager->has_required_items('MissingService'), 'Missing registered service rejected' );
	ok( !$manager->has_required_items('InvalidService'), 'Invalid registered service rejected' );
};
subtest 'Transitive service dependencies' => sub {
	my $manager = make_plugin_manager(
		{
			aligner => 'mafft',
			jobs_db => 'bigsdb_jobs'
		}
	);
	ok( $manager->has_required_items('DependentService'), 'Transitive requirements satisfied' );
	delete $manager->{'config'}->{'aligner'};
	ok( !$manager->has_required_items('DependentService'), 'Missing transitive dependency rejected' );
};
subtest 'Circular service dependencies rejected' => sub {
	my $manager = make_plugin_manager( {} );
	ok( !$manager->has_required_items('CircularServiceA'),  'Circular dependency rejected' );
	ok( !$manager->has_required_items('CircularServiceB'),  'Circular dependency rejected from either service' );
	ok( $manager->has_required_items('IndependentService'), 'Subsequent independent dependency check unaffected' );
};
done_testing;
