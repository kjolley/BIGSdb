#SequenceAlignment.pm - Internal multiple sequence alignment service
#for BIGSdb
#Written by Keith Jolley
#Copyright (c) 2018-2026, University of Oxford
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
package BIGSdb::Plugins::SequenceAlignment;
use strict;
use warnings;
use 5.010;
use parent qw(BIGSdb::Plugin);
use BIGSdb::Exceptions;
use BIGSdb::Plugins::Helpers::SequenceAlignment qw(align_sequences);
use BIGSdb::SequenceAnalysis                    qw(get_site_stats);
use Log::Log4perl                               qw(get_logger);
use Try::Tiny;
my $logger = get_logger('BIGSdb.Plugins.SequenceAlignment');
use constant MAX_SEQUENCES => 5000;
use constant MAX_RESIDUES  => 10_000_000;

sub get_attributes {
	return {
		name         => 'Sequence alignment',
		description  => 'Internal multiple sequence alignment service',
		module       => 'SequenceAlignment',
		version      => '1.0.0',
		dbtype       => 'sequences,isolates',
		seqdb_type   => 'sequences,schemes',
		section      => q(),
		requires     => 'aligner,offline_jobs',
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
		$self->_run_alignment_job( $job_id, $params );
	} catch {
		$logger->error("Job $job_id: $_");
		BIGSdb::Exception::Plugin->throw('Sequence alignment failed.');
	};
	return;
}

sub _run_alignment_job {
	my ( $self, $job_id, $params ) = @_;
	my $manager = $self->{'jobManager'};
	$manager->update_job_status(
		$job_id,
		{
			stage            => 'Preparing sequences',
			percent_complete => -1
		}
	);
	my $records   = $manager->get_job_data( $job_id, 'input' );
	my $data_type = $params->{'data_type'} // 'DNA';
	$self->_validate_input( $records, $data_type );
	$manager->update_job_status( $job_id, { stage => 'Aligning sequences' } );
	my $aligned = align_sequences(
		$records,
		{
			mafft_path    => $self->{'config'}->{'mafft_path'},
			mafft_threads => $self->{'config'}->{'mafft_threads'} // 1,
			muscle_path   => $self->{'config'}->{'muscle_path'},
			tmp_dir       => $self->{'config'}->{'secure_tmp_dir'}
		}
	);
	$manager->update_job_status( $job_id, { stage => 'Calculating site statistics' } );
	my $sites = get_site_stats( $aligned, { data_type => $data_type } );
	$manager->update_job_status( $job_id, { stage => 'Saving results' } );
	$manager->set_job_data_batch(
		$job_id,
		{
			alignment  => $aligned,
			site_stats => $sites,
			metadata   => {
				data_type        => $data_type,
				record_count     => scalar @$aligned,
				alignment_length => scalar @$sites,
				input_digest     => $params->{'input_digest'}
			}
		}
	);
	return;
}

sub _validate_input {
	my ( $self, $records, $data_type ) = @_;
	BIGSdb::Exception::Plugin->throw('Invalid sequence data type.')
	  if $data_type ne 'DNA' && $data_type ne 'peptide';
	BIGSdb::Exception::Plugin->throw('No sequence records available.')
	  if ref $records ne 'ARRAY' || !@$records;
	my $max_sequences = $self->{'config'}->{'sequence_alignment_max_sequences'} // MAX_SEQUENCES;
	my $max_residues  = $self->{'config'}->{'sequence_alignment_max_residues'}  // MAX_RESIDUES;
	BIGSdb::Exception::Plugin->throw('Sequence count exceeds alignment limit.')
	  if @$records > $max_sequences;
	my $residue_count = 0;
	foreach my $record (@$records) {
		BIGSdb::Exception::Plugin->throw('Invalid sequence record.')
		  if ref $record ne 'HASH'
		  || !defined $record->{'sequence'}
		  || !length $record->{'sequence'};
		$residue_count += length $record->{'sequence'};
		BIGSdb::Exception::Plugin->throw('Total sequence length exceeds alignment limit.')
		  if $residue_count > $max_residues;
	}
	return;
}
1;
