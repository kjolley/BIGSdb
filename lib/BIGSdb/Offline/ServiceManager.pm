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
package BIGSdb::Offline::ServiceManager;
use strict;
use warnings;
use 5.010;
use BIGSdb::Exceptions;
use Log::Log4perl qw(get_logger);
my $logger = get_logger('BIGSdb.Offline.ServiceManager');

sub new {
	my ( $class, $args ) = @_;
	my $self = {
		context => $args,
		cache   => {}
	};
	bless $self, $class;
	return $self;
}

sub _get_registry {
	return {
		SequenceAlignment   => 'BIGSdb::Offline::Services::SequenceAlignment',
		SequenceAcquisition => 'BIGSdb::Offline::Services::SequenceAcquisition'
	};
}

sub is_service {
	my ( $self, $name ) = @_;
	return 0 if !defined $name;
	my $registry = $self->_get_registry;
	return exists $registry->{$name} ? 1 : 0;
}

sub _load_service {
	my ( $self, $name ) = @_;
	return if !$self->is_service($name);
	my $cache = $self->{'cache'};
	if ( exists $cache->{$name} ) {
		return $cache->{$name};
	}
	my $registry = $self->_get_registry;
	my $class    = $registry->{$name};
	my $file     = $class;
	$file =~ s{::}{/}gx;
	$file .= '.pm';
	my $loaded = eval {
		require $file;
		1;
	};
	if ( !$loaded ) {
		$logger->warn("Cannot load computational service $name: $@");
		$cache->{$name} = undef;
		return;
	}
	if (   !$class->isa('BIGSdb::Offline::Service')
		|| !$class->can('run_job') )
	{
		$logger->warn("Invalid computational service: $name");
		$cache->{$name} = undef;
		return;
	}
	$cache->{$name} = $class;
	return $class;
}

sub get_service_attributes {
	my ( $self, $name ) = @_;
	my $class = $self->_load_service($name);
	return if !$class;
	return $class->get_attributes;
}

sub is_available {
	my ( $self, $name, $check_requirements ) = @_;
	my $attributes = $self->get_service_attributes($name);
	return 0 if !$attributes;
	my $requires = $attributes->{'requires'};
	return 1 if !defined $requires || !length $requires;
	return 0 if ref $check_requirements ne 'CODE';
	return $check_requirements->($requires) ? 1 : 0;
}

sub get_service {
	my ( $self, $name ) = @_;
	my $class = $self->_load_service($name);
	BIGSdb::Exception::Plugin::Invalid->throw('Computational service is unavailable')
	  if !$class;
	return $class->new( $self->{'context'} );
}
1;
