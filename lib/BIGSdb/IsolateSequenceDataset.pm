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
package BIGSdb::IsolateSequenceDataset;
use strict;
use warnings;
use 5.010;
use Log::Log4perl qw(get_logger);
use Try::Tiny;
use BIGSdb::SequenceDataset qw(group_sequence_records get_dataset_counts);
use BIGSdb::Utils;
my $logger = get_logger('BIGSdb.Plugins');

sub new {
	my ( $class, $args ) = @_;
	my $self = {
		datastore     => $args->{'datastore'},
		contigManager => $args->{'contigManager'},
		view          => $args->{'view'},
		allele_cache  => {}
	};
	bless $self, $class;
	return $self;
}

sub get_dataset {
	my ( $self, $locus, $isolate_ids, $options ) = @_;
	$options //= {};
	my $source = $options->{'source'} // 'designation';
	return if $source ne 'designation' && $source ne 'seqbin';
	my $locus_info = $self->{'datastore'}->get_locus_info($locus);
	return if !$locus_info;
	my $selection = $self->_validate_isolate_ids($isolate_ids);
	return { error => 'One or more selected isolates are unavailable.' }
	  if @{ $selection->{'invalid'} };
	my $records = $self->_get_records( $locus, $selection->{'valid'}, $locus_info, $options );
	my $dataset = group_sequence_records($records);
	my $counts  = get_dataset_counts($dataset);
	$dataset->{'counts'}    = $counts;
	$dataset->{'locus'}     = $locus;
	$dataset->{'data_type'} = $locus_info->{'data_type'};
	$dataset->{'selected_isolate_count'} =
	  scalar @{ $selection->{'valid'} };
	$dataset->{'excluded_isolate_count'} =
	  $dataset->{'selected_isolate_count'} - $counts->{'isolate_count'};
	$dataset->{'options'} = {
		source              => $source,
		exclude_incompletes => $options->{'exclude_incompletes'} ? 1 : 0
	};
	return $dataset;
}


sub _validate_isolate_ids {
	my ( $self, $isolate_ids ) = @_;

	my $available = $self->{'datastore'}->run_query(
		"SELECT id FROM $self->{'view'}",
		undef,
		{ fetch => 'col_arrayref' }
	);

	my %available = map { $_ => 1 } @$available;
	my %seen;
	my ( @valid, @invalid );

	foreach my $id (@$isolate_ids) {
		next if $seen{$id}++;

		if ( $available{$id} ) {
			push @valid, $id;
		} else {
			push @invalid, $id;
		}
	}

	@valid = sort { $a <=> $b } @valid;

	return {
		valid   => \@valid,
		invalid => \@invalid
	};
}

sub _get_records {
	my ( $self, $locus, $isolate_ids, $locus_info, $options ) = @_;

	my @records;
	my $locus_object = $self->{'datastore'}->get_locus($locus);

	foreach my $isolate_id (@$isolate_ids) {
		my $isolate_records = $self->_get_isolate_records(
			$locus,
			$isolate_id,
			{
				%$options,
				locus_object => $locus_object,
				data_type    => $locus_info->{'data_type'}
			}
		);

		push @records, @$isolate_records;
	}

	return \@records;
}

sub _get_isolate_records {
	my ( $self, $locus, $isolate_id, $options ) = @_;

	my $source = $options->{'source'} // 'designation';

	if ( $source eq 'seqbin' && $options->{'data_type'} eq 'DNA' ) {
		my $records = $self->_get_tagged_records(
			$locus, $isolate_id, $options
		);

		return $records if @$records;
	}

	my $records = $self->_get_designated_records(
		$locus, $isolate_id, $options
	);

	return $records if @$records;

	if ( $source eq 'designation' && $options->{'data_type'} eq 'DNA' ) {
		return $self->_get_tagged_records(
			$locus, $isolate_id, $options
		);
	}

	return [];
}

sub _get_designated_records {
	my ( $self, $locus, $isolate_id, $options ) = @_;

	my $locus_object = $options->{'locus_object'};
	return [] if !$locus_object;

	my $allele_ids = $self->{'datastore'}->get_allele_ids(
		$isolate_id, $locus
	);

	my %seen;
	my @records;

	foreach my $allele_id ( sort @$allele_ids ) {
		next if $seen{$allele_id}++;
		next if grep { $_ eq $allele_id } qw(0 N P);

		my $sequence = $self->_get_designated_sequence(
			$locus, $allele_id, $locus_object
		);

		next if !defined $sequence || !length $sequence;

		push @records,
		  {
			id         => "$isolate_id:allele:$allele_id",
			isolate_id => $isolate_id,
			allele_id  => "$allele_id",
			source     => 'designation',
			sequence   => $sequence
		  };
	}

	return \@records;
}

sub _get_designated_sequence {
	my ( $self, $locus, $allele_id, $locus_object ) = @_;

	my $cache = $self->{'allele_cache'}->{$locus} //= {};

	return $cache->{$allele_id}
	  if exists $cache->{$allele_id};

	my $sequence;

	try {
		my $sequence_ref = $locus_object->get_allele_sequence($allele_id);

		$sequence = $$sequence_ref
		  if ref $sequence_ref eq 'SCALAR';
	} catch {
		if ( $_->isa('BIGSdb::Exception::Database::Connection') ) {
			$logger->warn("Unable to retrieve $locus-$allele_id: $_");
		} else {
			die $_;
		}
	};

	$cache->{$allele_id} = $sequence;

	return $sequence;
}

sub _get_tagged_records {
	my ( $self, $locus, $isolate_id, $options ) = @_;

	return [] if !$self->{'contigManager'};

	my $tags = $self->{'datastore'}->get_allele_sequence(
		$isolate_id, $locus
	);

	my @records;

	foreach my $tag ( sort { $a->{'id'} <=> $b->{'id'} } @$tags ) {
		next if $options->{'exclude_incompletes'} && !$tag->{'complete'};

		my $sequence = $self->_get_tagged_sequence($tag);

		next if !defined $sequence || !length $sequence;

		push @records,
		  {
			id         => "$isolate_id:tag:$tag->{'id'}",
			isolate_id => $isolate_id,
			tag_id     => $tag->{'id'},
			source     => 'seqbin',
			sequence   => $sequence
		  };
	}

	return \@records;
}

sub _get_tagged_sequence {
	my ( $self, $tag ) = @_;

	my $fragment = $self->{'contigManager'}->get_contig_fragment(
		{
			seqbin_id => $tag->{'seqbin_id'},
			start     => $tag->{'start_pos'},
			end       => $tag->{'end_pos'},
			reverse   => $tag->{'reverse'},
			flanking  => 0
		}
	);

	return if !$fragment;

	return $fragment->{'seq'};
}

1;
