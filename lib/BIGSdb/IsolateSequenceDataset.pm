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
use BIGSdb::Exceptions;
use BIGSdb::SequenceDataset qw(group_sequence_records get_dataset_counts);
use BIGSdb::Utils;
use constant TEMP_TABLE_THRESHOLD => 1000;
my $logger = get_logger('BIGSdb.Plugins');

sub new {
	my ( $class, $args ) = @_;
	my $self = {
		datastore     => $args->{'datastore'},
		contigManager => $args->{'contigManager'},
		view          => $args->{'view'},
		db            => $args->{'db'},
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
	my $selection = $self->validate_isolate_ids($isolate_ids);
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

sub all_isolates_visible {
	my ( $self, $isolate_ids ) = @_;
	return 0 if ref $isolate_ids ne 'ARRAY' || !@$isolate_ids;
	my %seen;
	foreach my $id (@$isolate_ids) {
		return 0 if !defined $id;
		return 0 if $id !~ /\A[1-9][0-9]{0,9}\z/x || $id > 2_147_483_647;
		return 0 if $seen{$id}++;
	}
	my $datastore = $self->{'datastore'};
	my $view      = $self->{'view'};
	my $count;
	if ( @$isolate_ids < TEMP_TABLE_THRESHOLD ) {
		my $placeholders = join ',', ('?') x @$isolate_ids;
		$count =
		  $datastore->run_query( "SELECT COUNT(DISTINCT id) FROM $view WHERE id IN ($placeholders)", $isolate_ids );
	} else {
		my $temp_table = $datastore->create_temp_list_table_from_array( 'integer', $isolate_ids );
		BIGSdb::Exception::Database::Connection->throw('Cannot create isolate selection table')
		  if !$temp_table;
		try {
			$self->{'db'}->do("ANALYZE $temp_table");
			$count = $datastore->run_query(
				"SELECT COUNT(DISTINCT id) FROM $view " . "WHERE id IN (SELECT value FROM $temp_table)" );
		} finally {
			$self->{'db'}->do("DROP TABLE $temp_table");
		};
	}
	return 0 if !defined $count;
	return $count == @$isolate_ids ? 1 : 0;
}

sub validate_isolate_ids {
	my ( $self, $isolate_ids ) = @_;
	my %seen;
	my ( @requested, @invalid );
	foreach my $id (@$isolate_ids) {
		next if !defined $id || !length $id;
		next if $seen{$id}++;
		if ( $id !~ /\A[1-9][0-9]{0,9}\z/x || $id > 2_147_483_647 ) {
			push @invalid, $id;
			next;
		}
		push @requested, $id;
	}
	my $available = $self->_get_visible_isolate_ids( \@requested );
	my %available = map { $_ => 1 } @$available;
	my @valid;
	foreach my $id (@requested) {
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

sub _get_visible_isolate_ids {
	my ( $self, $isolate_ids ) = @_;
	return [] if !@$isolate_ids;
	my $datastore = $self->{'datastore'};
	my $view      = $self->{'view'};
	my $available;
	if ( @$isolate_ids < TEMP_TABLE_THRESHOLD ) {
		my $placeholders = join ',', ('?') x @$isolate_ids;
		$available = $datastore->run_query( "SELECT DISTINCT id FROM $view WHERE id IN ($placeholders)",
			$isolate_ids, { fetch => 'col_arrayref' } );
	} else {
		my $temp_table = $datastore->create_temp_list_table_from_array( 'integer', $isolate_ids );
		BIGSdb::Exception::Database::Connection->throw('Cannot create isolate selection table')
		  if !$temp_table;
		try {
			$self->{'db'}->do("ANALYZE $temp_table");
			$available =
			  $datastore->run_query( "SELECT DISTINCT id FROM $view WHERE id IN (SELECT value FROM $temp_table)",
				undef, { fetch => 'col_arrayref' } );
		} finally {
			$self->{'db'}->do("DROP TABLE $temp_table");
		};
	}
	BIGSdb::Exception::Database::Connection->throw('Cannot validate isolate selection')
	  if !defined $available;
	return $available;
}

sub _get_records {
	my ( $self, $locus, $isolate_ids, $locus_info, $options ) = @_;
	return [] if !@$isolate_ids;
	my $metadata          = $self->_get_sequence_metadata( $locus, $isolate_ids, $locus_info, $options );
	my $retrieval_options = {
		%$options,
		locus_object => $self->{'datastore'}->get_locus($locus),
		data_type    => $locus_info->{'data_type'},
		designations => $metadata->{'designations'},
		tags         => $metadata->{'tags'}
	};
	my @records;
	foreach my $isolate_id (@$isolate_ids) {
		my $isolate_records = $self->_get_isolate_records( $locus, $isolate_id, $retrieval_options );
		push @records, @$isolate_records;
	}
	return \@records;
}

sub _get_sequence_metadata {
	my ( $self, $locus, $isolate_ids, $locus_info, $options ) = @_;
	my $datastore = $self->{'datastore'};
	my ( $temp_table, $clause, @params );
	if ( @$isolate_ids < TEMP_TABLE_THRESHOLD ) {
		my $placeholders = join ',', ('?') x @$isolate_ids;
		$clause = "isolate_id IN ($placeholders)";
		@params = @$isolate_ids;
	} else {
		$temp_table = $datastore->create_temp_list_table_from_array( 'integer', $isolate_ids );
		BIGSdb::Exception::Database::Connection->throw('Cannot create isolate selection table') if !$temp_table;
		$self->{'db'}->do("ANALYZE $temp_table");
		$clause = "isolate_id IN (SELECT value FROM $temp_table)";
	}
	my $filter = {
		clause => $clause,
		params => \@params
	};
	my $designations = $self->_get_designation_metadata( $locus, $filter );
	my $tags         = {};
	if (   $locus_info->{'data_type'} eq 'DNA'
		&& $self->{'contigManager'} )
	{
		$tags = $self->_get_tag_metadata( $locus, $filter, $options );
	}
	$self->{'db'}->do("DROP TABLE $temp_table")
	  if defined $temp_table;
	return {
		designations => $designations,
		tags         => $tags
	};
}

sub _get_designation_metadata {
	my ( $self, $locus, $filter ) = @_;
	my $qry =
		'SELECT DISTINCT isolate_id,allele_id FROM allele_designations '
	  . "WHERE locus=? AND $filter->{'clause'} "
	  . q(AND allele_id NOT IN ('0','N','P') )
	  . 'ORDER BY isolate_id,allele_id';
	my $rows =
	  $self->{'datastore'}->run_query( $qry, [ $locus, @{ $filter->{'params'} } ], { fetch => 'all_arrayref' } );
	my %designations;
	foreach my $row (@$rows) {
		push @{ $designations{ $row->[0] } }, $row->[1];
	}
	return \%designations;
}

sub _get_tag_metadata {
	my ( $self, $locus, $filter, $options ) = @_;
	my $qry =
		'SELECT isolate_id,id,seqbin_id,start_pos,end_pos,reverse,complete '
	  . "FROM allele_sequences WHERE locus=? AND $filter->{'clause'}";
	$qry .= ' AND complete' if $options->{'exclude_incompletes'};
	$qry .= ' ORDER BY isolate_id,id';
	my $rows = $self->{'datastore'}
	  ->run_query( $qry, [ $locus, @{ $filter->{'params'} } ], { fetch => 'all_arrayref', slice => {} } );
	my %tags;
	foreach my $row (@$rows) {
		push @{ $tags{ $row->{'isolate_id'} } }, $row;
	}
	return \%tags;
}

sub _get_isolate_records {
	my ( $self, $locus, $isolate_id, $options ) = @_;
	my $source = $options->{'source'} // 'designation';
	if ( $source eq 'seqbin' && $options->{'data_type'} eq 'DNA' ) {
		my $records = $self->_get_tagged_records( $locus, $isolate_id, $options );
		return $records if @$records;
	}
	my $records = $self->_get_designated_records( $locus, $isolate_id, $options );
	return $records if @$records;
	if ( $source eq 'designation' && $options->{'data_type'} eq 'DNA' ) {
		return $self->_get_tagged_records( $locus, $isolate_id, $options );
	}
	return [];
}

sub _get_designated_records {
	my ( $self, $locus, $isolate_id, $options ) = @_;
	my $locus_object = $options->{'locus_object'};
	return [] if !$locus_object;
	my $allele_ids = $options->{'designations'}->{$isolate_id} // [];
	my @records;
	foreach my $allele_id (@$allele_ids) {
		my $sequence = $self->_get_designated_sequence( $locus, $allele_id, $locus_object );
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
	my $tags = $options->{'tags'}->{$isolate_id} // [];
	my @records;
	foreach my $tag (@$tags) {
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
