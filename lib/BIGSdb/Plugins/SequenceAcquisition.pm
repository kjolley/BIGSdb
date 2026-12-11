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
package BIGSdb::Plugins::SequenceAcquisition;
use strict;
use warnings;
use 5.010;
use parent qw(BIGSdb::Plugin);
use BIGSdb::Exceptions;
use BIGSdb::IsolateSequenceDataset;
use Log::Log4perl qw(get_logger);
use Try::Tiny;
my $logger = get_logger('BIGSdb.Plugins.SequenceAcquisition');

sub get_attributes {
	return {
		name         => 'Sequence acquisition',
		description  => 'Internal isolate sequence acquisition service',
		module       => 'SequenceAcquisition',
		version      => '1.0.0',
		dbtype       => 'isolates',
		section      => q(),
		requires     => 'offline_jobs',
		internal_job => 1
	};
}

sub run {
	my ($self) = @_;
	$self->print_bad_status( { message => q(This plugin is an internal computational service.) } );
	return;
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
	my $dataset = $provider->get_dataset(
		$params->{'locus'},
		$ids,
		{
			source              => $params->{'source'},
			exclude_incompletes => $params->{'exclude_incompletes'}
		}
	);
	BIGSdb::Exception::Plugin->throw('Cannot acquire isolate sequence dataset.')
	  if !$dataset || $dataset->{'error'};
	$manager->update_job_status( $job_id, { stage => 'Saving acquired dataset' } );
	$manager->set_job_data_batch(
		$job_id,
		{
			input            => $dataset->{'records'},
			membership       => $dataset->{'membership'},
			dataset_metadata => $self->_get_dataset_metadata($dataset)
		}
	);
	return;
}

sub _get_dataset_provider {
	my ($self) = @_;
	return BIGSdb::IsolateSequenceDataset->new(
		{
			db            => $self->{'db'},
			datastore     => $self->{'datastore'},
			contigManager => $self->{'contigManager'},
			view          => $self->{'system'}->{'view'}
		}
	);
}

sub _validate_acquisition_request {
	my ( $self, $params, $ids ) = @_;
	BIGSdb::Exception::Plugin->throw('Invalid database type.')
	  if ( $self->{'system'}->{'dbtype'} // q() ) ne 'isolates';
	BIGSdb::Exception::Plugin->throw('Invalid isolate selection.')
	  if ref $ids ne 'ARRAY' || !@$ids;
	my $source = $params->{'source'} // q();
	BIGSdb::Exception::Plugin->throw('Invalid sequence source.')
	  if $source ne 'designation' && $source ne 'seqbin';
	my $exclude = $params->{'exclude_incompletes'} // q();
	BIGSdb::Exception::Plugin->throw('Invalid incomplete sequence option.')
	  if $exclude !~ /\A[01]\z/x;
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
	BIGSdb::Exception::Plugin->throw('Invalid peptide sequence source.')
	  if $locus_info->{'data_type'} ne 'DNA' && $source ne 'designation';
	BIGSdb::Exception::Plugin->throw('Contig manager is unavailable.')
	  if $locus_info->{'data_type'} eq 'DNA' && !$self->{'contigManager'};
	return;
}

sub _get_dataset_metadata {
	my ( $self, $dataset ) = @_;
	return {
		version                => 1,
		dataset_type           => 'isolate_sequences',
		locus                  => $dataset->{'locus'},
		data_type              => $dataset->{'data_type'},
		counts                 => $dataset->{'counts'},
		options                => $dataset->{'options'},
		selected_isolate_count => $dataset->{'selected_isolate_count'},
		excluded_isolate_count => $dataset->{'excluded_isolate_count'}
	};
}
1;
