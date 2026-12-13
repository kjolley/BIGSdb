#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use Log::Log4perl qw(:easy);
use BIGSdb::Offline::RunJobs;
use BIGSdb::Exceptions;
## no critic (Modules::ProhibitMultiplePackages)
Log::Log4perl->easy_init($OFF);
{

	package MockDispatchServiceManager;

	sub is_service {
		my ( $self, $name ) = @_;
		return exists $self->{'services'}->{$name};
	}

	sub is_available {
		my ( $self, $name, $check_requirements ) = @_;
		$self->{'availability_calls'}++;
		my $service = $self->{'services'}->{$name};
		return 0 if !$service->{'available'};
		return $check_requirements->( $service->{'requires'} );
	}

	sub get_service {
		my ( $self, $name ) = @_;
		$self->{'get_service_calls'}++;
		return $self->{'services'}->{$name}->{'handler'};
	}
}
{

	package MockDispatchPluginManager;

	sub has_required_items {
		my ( $self, $requires ) = @_;
		$self->{'checked_requirements'} = $requires;
		return $self->{'requirements_available'};
	}

	sub get_plugin {
		my ( $self, $name ) = @_;
		$self->{'get_plugin_calls'}++;
		return $self->{'plugins'}->{$name}
		  if exists $self->{'plugins'}->{$name};
		BIGSdb::Exception::Plugin::Invalid->throw('Plugin does not exist');
		return;
	}
}

sub make_runner {
	my $service_handler = bless {}, 'MockServiceHandler';
	my $plugin_handler  = bless {}, 'MockPluginHandler';
	my $service_manager = bless {
		services => {
			TestService => {
				available => 1,
				requires  => 'offline_jobs',
				handler   => $service_handler
			}
		}
	  },
	  'MockDispatchServiceManager';
	my $plugin_manager = bless {
		requirements_available => 1,
		plugins                => {
			TestPlugin  => $plugin_handler,
			TestService => $plugin_handler
		}
	  },
	  'MockDispatchPluginManager';
	my $runner = bless {
		serviceManager => $service_manager,
		pluginManager  => $plugin_manager
	  },
	  'BIGSdb::Offline::RunJobs';
	return ( $runner, $service_handler, $plugin_handler );
}
subtest 'Registered service dispatch' => sub {
	my ( $runner, $service_handler ) = make_runner();
	is( $runner->_get_perl_job_handler('TestService'),         $service_handler, 'Registered service selected' );
	is( $runner->{'pluginManager'}->{'checked_requirements'},  'offline_jobs',   'Worker requirements checked' );
	is( $runner->{'pluginManager'}->{'get_plugin_calls'} // 0, 0, 'Service does not use conventional plugin lookup' );
};
subtest 'Conventional plugin dispatch' => sub {
	my ( $runner, undef, $plugin_handler ) = make_runner();
	is( $runner->_get_perl_job_handler('TestPlugin'),            $plugin_handler, 'Conventional plugin selected' );
	is( $runner->{'serviceManager'}->{'get_service_calls'} // 0, 0,               'No service instantiated' );
};
subtest 'Unavailable registered service does not fall back to plugin' => sub {
	my ($runner) = make_runner();
	$runner->{'serviceManager'}->{'services'}->{'TestService'}->{'available'} = 0;
	my $success = eval {
		$runner->_get_perl_job_handler('TestService');
		1;
	};
	ok( !$success, 'Unavailable service rejected' );
	isa_ok( $@, 'BIGSdb::Exception::Plugin' );
	is( $runner->{'pluginManager'}->{'get_plugin_calls'} // 0, 0, 'No fallback to identically named plugin' );
};
subtest 'Missing worker dependency prevents service execution' => sub {
	my ($runner) = make_runner();
	$runner->{'pluginManager'}->{'requirements_available'} = 0;
	my $success = eval {
		$runner->_get_perl_job_handler('TestService');
		1;
	};
	ok( !$success, 'Missing worker dependency rejected' );
	isa_ok( $@, 'BIGSdb::Exception::Plugin' );
	is( $runner->{'serviceManager'}->{'get_service_calls'} // 0, 0, 'Service not instantiated' );
};
subtest 'Unknown job handler rejected' => sub {
	my ($runner) = make_runner();
	my $success = eval {
		$runner->_get_perl_job_handler('UnknownModule');
		1;
	};
	ok( !$success, 'Unknown module rejected' );
	isa_ok( $@, 'BIGSdb::Exception::Plugin::Invalid' );
};
done_testing;
