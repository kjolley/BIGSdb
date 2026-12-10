#SequenceAlignment.pm - Internal multiple sequence alignment service
#for BIGSdb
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
package BIGSdb::Plugins::SequenceAlignment;
use strict;
use warnings;
use 5.010;
use parent qw(BIGSdb::Plugin);
use BIGSdb::Exceptions;
use BIGSdb::Plugins::Helpers::SequenceAlignment qw(
  align_sequences
  align_protein_sequences
);
use BIGSdb::SequenceAnalysis qw(
  get_site_stats
  get_sequence_stats
  translate_records
  group_identical_sequences
);
use Log::Log4perl qw(get_logger);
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
	my $operation = $params->{'operation'} // 'align';
	try {
		if ( $operation eq 'align' ) {
			$self->_run_alignment_job( $job_id, $params );
		} elsif ( $operation eq 'translate' ) {
			$self->_run_translation_job( $job_id, $params );
		} else {
			BIGSdb::Exception::Plugin->throw('Invalid sequence analysis operation.');
		}
	} catch {
		$logger->error("Job $job_id: $_");
		BIGSdb::Exception::Plugin->throw('Sequence analysis failed.');
	};
	return;
}

sub _get_aligner_options {
	my ( $self, $data_type ) = @_;
	return {
		mafft_path    => $self->{'config'}->{'mafft_path'},
		mafft_threads => $self->{'config'}->{'mafft_threads'} // 1,
		muscle_path   => $self->{'config'}->{'muscle_path'},
		tmp_dir       => $self->{'config'}->{'secure_tmp_dir'},
		data_type     => $data_type
	};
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
	my $aligned = align_sequences( $records, $self->_get_aligner_options($data_type) );
	$manager->update_job_status( $job_id, { stage => 'Calculating site statistics' } );
	my $results = $self->_get_alignment_results( $aligned, $params );
	$manager->update_job_status( $job_id, { stage => 'Saving results' } );
	$manager->set_job_data_batch( $job_id, $results );
	return;
}

sub _is_isolate_dataset {
	my ( $self, $params ) = @_;
	return ( $params->{'dataset_type'} // q() ) eq 'isolate_sequences';
}

sub _get_alignment_results {
	my ( $self, $aligned, $params ) = @_;
	my $data_type = $params->{'data_type'} // 'DNA';
	my $sites     = get_site_stats( $aligned, { data_type => $data_type } );
	my $results   = {
		alignment  => $aligned,
		site_stats => $sites,
		metadata   => {
			data_type        => $data_type,
			record_count     => scalar @$aligned,
			alignment_length => scalar @$sites,
			input_digest     => $params->{'input_digest'}
		}
	};
	if ( $self->_is_isolate_dataset($params) ) {
		my $unique_records = [ map { +{ %$_, weight => 1 } } @$aligned ];
		$results->{'unique_site_stats'} = get_site_stats( $unique_records, { data_type => $data_type } );
		$results->{'metadata'}->{'dataset_type'} = 'isolate_sequences';
		$results->{'metadata'}->{'sequence_occurrence_count'} =
		  $sites->[0]->{'sequence_count'};
	}
	return $results;
}

sub _run_translation_job {
	my ( $self, $job_id, $params ) = @_;
	my $manager = $self->{'jobManager'};
	$manager->update_job_status(
		$job_id,
		{
			stage            => 'Preparing sequences',
			percent_complete => -1
		}
	);
	my $records = $manager->get_job_data( $job_id, 'input' );
	BIGSdb::Exception::Plugin->throw('Translation requires nucleotide sequences.')
	  if ( $params->{'data_type'} // 'DNA' ) ne 'DNA';
	$self->_validate_input( $records, 'DNA' );
	$manager->update_job_status( $job_id, { stage => 'Translating allele sequences' } );
	my $translated = translate_records(
		$records,
		{
			orf               => $params->{'orf'}               // 1,
			translation_table => $params->{'translation_table'} // 11
		}
	);
	$manager->update_job_status( $job_id, { stage => 'Identifying distinct protein sequences' } );
	my $groups  = group_identical_sequences($translated);
	my $aligned = $self->_align_protein_groups( $job_id, $groups );
	$manager->update_job_status( $job_id, { stage => 'Calculating protein statistics' } );
	my $results = $self->_get_translation_results( $translated, $groups, $aligned, $params );
	$manager->update_job_status( $job_id, { stage => 'Saving results' } );
	$manager->set_job_data_batch( $job_id, $results );
	return;
}

sub _align_protein_groups {
	my ( $self, $job_id, $groups ) = @_;
	my @nonempty = grep { length $_->{'sequence'} } @$groups;
	return [] if !@nonempty;
	my %lengths = map { length( $_->{'sequence'} ) => 1 } @nonempty;
	return \@nonempty if keys %lengths == 1;
	$self->{'jobManager'}->update_job_status( $job_id, { stage => 'Aligning distinct protein sequences' } );
	return align_protein_sequences( \@nonempty, $self->_get_aligner_options('peptide') );
}

sub _get_translation_results {
	my ( $self, $translated, $groups, $aligned, $params ) = @_;
	my $sites         = get_site_stats( $aligned, { data_type => 'peptide' } );
	my $unique_groups = [ map { +{ %$_, weight => 1 } } @$aligned ];
	my $unique_sites  = get_site_stats( $unique_groups, { data_type => 'peptide' } );
	my $translation_stats =
	  [ map { +{ id => $_->{'id'}, weight => $_->{'weight'}, %{ $_->{'translation_stats'} } } } @$translated ];
	my $summary = $self->_get_translation_summary( $translated, $groups, $aligned );
	my $results = {
		translation_stats => $translation_stats,
		protein_groups    => $groups,
		alignment         => $aligned,
		site_stats        => $sites,
		unique_site_stats => $unique_sites,
		summary           => $summary,
		metadata          => {
			operation         => 'translate',
			data_type         => 'peptide',
			orf               => $params->{'orf'}               // 1,
			translation_table => $params->{'translation_table'} // 11,
			record_count      => scalar @$aligned,
			alignment_length  => scalar @$sites,
			input_digest      => $params->{'input_digest'}
		}
	};
	if ( $self->_is_isolate_dataset($params) ) {
		$self->_add_isolate_translation_results( $results, $translated, $aligned );
	}
	return $results;
}

sub _get_translation_summary {
	my ( $self, $translated, $groups, $aligned ) = @_;
	my $summary = {
		allele_count                  => 0,
		translated_allele_count       => 0,
		empty_translation_count       => 0,
		alleles_with_internal_stops   => 0,
		alleles_with_terminal_stop    => 0,
		alleles_with_ambiguity        => 0,
		alleles_with_incomplete_codon => 0,
		protein_group_count           => scalar @$groups,
		aligned_protein_count         => scalar @$aligned
	};
	foreach my $record (@$translated) {
		my $weight = $record->{'weight'} // 1;
		my $stats  = $record->{'translation_stats'};
		$summary->{'allele_count'} += $weight;
		if ( length $record->{'sequence'} ) {
			$summary->{'translated_allele_count'} += $weight;
		} else {
			$summary->{'empty_translation_count'} += $weight;
		}
		$summary->{'alleles_with_internal_stops'} += $weight
		  if $stats->{'internal_stops'};
		$summary->{'alleles_with_terminal_stop'} += $weight
		  if $stats->{'terminal_stop'};
		$summary->{'alleles_with_ambiguity'} += $weight
		  if $stats->{'ambiguous_count'};
		$summary->{'alleles_with_incomplete_codon'} += $weight
		  if $stats->{'incomplete_codon'};
	}
	my @nonempty = grep { length $_->{'sequence'} } @$groups;
	my $stats    = get_sequence_stats( \@nonempty, { data_type => 'peptide' } );
	foreach my $key (qw(min_length max_length mean_length median_length length_counts)) {
		$summary->{$key} = $stats->{$key};
	}
	return $summary;
}

sub _get_sequence_weighted_protein_sites {
	my ( $self, $aligned ) = @_;
	my @records;
	foreach my $group (@$aligned) {
		push @records, { %$group, weight => scalar @{ $group->{'allele_ids'} } };
	}
	return get_site_stats( \@records, { data_type => 'peptide' } );
}

sub _add_isolate_translation_results {
	my ( $self, $results, $translated, $aligned ) = @_;
	$results->{'sequence_site_stats'} = $self->_get_sequence_weighted_protein_sites($aligned);
	my $summary = $results->{'summary'};
	my $translated_count =
	  grep { length $_->{'sequence'} } @$translated;
	$summary->{'distinct_sequence_count'}     = scalar @$translated;
	$summary->{'translated_sequence_count'}   = $translated_count;
	$summary->{'empty_sequence_count'}        = @$translated - $translated_count;
	$summary->{'sequence_occurrence_count'}   = $summary->{'allele_count'};
	$summary->{'translated_occurrence_count'} = $summary->{'translated_allele_count'};
	$summary->{'empty_occurrence_count'}      = $summary->{'empty_translation_count'};
	$results->{'metadata'}->{'dataset_type'}  = 'isolate_sequences';
	$results->{'metadata'}->{'sequence_occurrence_count'} =
	  $summary->{'sequence_occurrence_count'};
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
		my $weight = $record->{'weight'} // 1;
		BIGSdb::Exception::Plugin->throw('Invalid sequence occurrence weight.')
		  if ref $weight || $weight !~ /\A[1-9][0-9]*\z/x;
		$residue_count += length $record->{'sequence'};
		BIGSdb::Exception::Plugin->throw('Total sequence length exceeds alignment limit.')
		  if $residue_count > $max_residues;
	}
	return;
}
1;
