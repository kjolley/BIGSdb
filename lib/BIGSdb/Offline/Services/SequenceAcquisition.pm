#SequenceAcquisition.pm - Computational service for BIGSdb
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
package BIGSdb::Offline::Services::SequenceAcquisition;
use strict;
use warnings;
use 5.010;
use parent qw(BIGSdb::Offline::Service);
use BIGSdb::Exceptions;
use BIGSdb::IsolateSequenceDataset;
use BIGSdb::SequenceDataset qw(get_sequence_allele_index);
use Log::Log4perl           qw(get_logger);
use Try::Tiny;
my $logger = get_logger('BIGSdb.Offline.Services');

sub get_attributes {
	return {
		name        => 'Sequence acquisition',
		description => 'Acquisition of designated allele sequences from isolate databases',
		version     => '1.0.0',
		requires    => 'offline_jobs'
	};
}

sub run_job {
	my ( $self, $job_id, $params ) = @_;
	try {
		$self->_run_acquisition_job( $job_id, $params );
	} catch {
		$logger->error("Job $job_id: $_");
		BIGSdb::Exception::Plugin->throw('Sequence acquisition failed.');
	};
	return;
}

sub _run_acquisition_job {
	my ( $self, $job_id, $params ) = @_;
	my $manager = $self->{'jobManager'};
	$manager->update_job_status(
		$job_id,
		{
			stage            => 'Preparing isolate selection',
			percent_complete => -1
		}
	);
	my $ids = $manager->get_job_data( $job_id, 'isolate_ids' );
	$self->_validate_acquisition_request( $params, $ids );
	my $provider = $self->_get_dataset_provider;
	$manager->update_job_status( $job_id, { stage => 'Retrieving isolate sequences' } );
	my $dataset = $provider->get_dataset( $params->{'locus'}, $ids );
	BIGSdb::Exception::Plugin->throw('Cannot acquire isolate sequence dataset.')
	  if !$dataset || $dataset->{'error'};
	my $allele_index = get_sequence_allele_index( $dataset->{'membership'} );
	BIGSdb::Exception::Plugin->throw('Cannot construct sequence allele index.')
	  if !$allele_index;
	$manager->update_job_status( $job_id, { stage => 'Saving acquired dataset' } );
	$manager->set_job_data_batch(
		$job_id,
		{
			input               => $dataset->{'records'},
			membership          => $dataset->{'membership'},
			sequence_allele_ids => $allele_index,
			dataset_metadata    => $self->_get_dataset_metadata($dataset)
		}
	);
	return;
}

sub _get_dataset_provider {
	my ($self) = @_;
	return BIGSdb::IsolateSequenceDataset->new(
		{
			db        => $self->{'db'},
			datastore => $self->{'datastore'},
			view      => $self->{'system'}->{'view'}
		}
	);
}

sub _validate_acquisition_request {
	my ( $self, $params, $ids ) = @_;
	BIGSdb::Exception::Plugin->throw('Invalid database type.')
	  if ( $self->{'system'}->{'dbtype'} // q() ) ne 'isolates';
	BIGSdb::Exception::Plugin->throw('Invalid dataset type.')
	  if ( $params->{'dataset_type'} // q() ) ne 'isolate_sequences';
	BIGSdb::Exception::Plugin->throw('Unsupported dataset version.')
	  if ( $params->{'dataset_version'} // q() ) ne '2';
	BIGSdb::Exception::Plugin->throw('Invalid isolate selection.')
	  if ref $ids ne 'ARRAY' || !@$ids;
	my $locus = $params->{'locus'};
	BIGSdb::Exception::Plugin->throw('No locus selected.')
	  if !defined $locus || !length $locus;
	my ( $display_loci, undef ) = $self->{'datastore'}->get_locus_list(
		{
			set_id                 => $params->{'set_id'},
			no_list_by_common_name => 1
		}
	);
	my $allowed = 0;

	foreach my $display_locus (@$display_loci) {
		my $actual_locus = $display_locus;
		$actual_locus =~ s/^cn_//x;
		if ( $actual_locus eq $locus ) {
			$allowed = 1;
			last;
		}
	}
	BIGSdb::Exception::Plugin->throw('Selected locus is unavailable.')
	  if !$allowed;
	my $locus_info = $self->{'datastore'}->get_locus_info($locus);
	BIGSdb::Exception::Plugin->throw('Selected locus is unavailable.')
	  if !$locus_info;
	BIGSdb::Exception::Plugin->throw('Locus data type has changed.')
	  if ( $params->{'data_type'} // q() ) ne $locus_info->{'data_type'};
	return;
}

sub _get_dataset_metadata {
	my ( $self, $dataset ) = @_;
	return {
		version                => 2,
		dataset_type           => 'isolate_sequences',
		locus                  => $dataset->{'locus'},
		data_type              => $dataset->{'data_type'},
		counts                 => $dataset->{'counts'},
		selected_isolate_count => $dataset->{'selected_isolate_count'},
		excluded_isolate_count => $dataset->{'excluded_isolate_count'}
	};
}
1;
