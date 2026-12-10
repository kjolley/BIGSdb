#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use BIGSdb::IsolateSequenceDataset;
{

	package TestLocus;

	sub get_allele_sequence {
		my ( $self, $id ) = @_;
		$self->{'calls'}->{$id}++;
		return \$self->{'sequences'}->{$id};
	}
}
{

	package TestDatastore;

	sub run_query {
		my ( $self, $qry, $values ) = @_;
		if ( $qry =~ /\ASELECT\ id\ FROM\ /x ) {
			return $self->{'isolates'};
		}
		if ( $qry =~ /isolate_id\ IN\ \(\?/x ) {
			my ( undef, @ids ) = @$values;
			$self->{'selected_ids'} = \@ids;
		}
		if ( $qry =~ /FROM\ allele_designations/x ) {
			return $self->_get_designation_rows;
		}
		if ( $qry =~ /FROM\ allele_sequences/x ) {
			return $self->_get_tag_rows($qry);
		}
		die "Unexpected query: $qry";
	}

	sub create_temp_list_table_from_array {
		my ( $self, $type, $ids ) = @_;
		$self->{'selected_ids'} = [@$ids];
		return 'temp_isolate_selection';
	}

	sub get_locus_info {
		my ($self) = @_;
		return { data_type => $self->{'data_type'} // 'DNA' };
	}

	sub get_locus {
		my ($self) = @_;
		return $self->{'locus'};
	}

	sub _get_designation_rows {
		my ($self) = @_;
		$self->{'designation_queries'}++;
		my @rows;
		foreach my $id ( @{ $self->{'selected_ids'} } ) {
			my $allele_ids = $self->{'designations'}->{$id} // [];
			my %seen;
			foreach my $allele_id ( sort @$allele_ids ) {
				next if $seen{$allele_id}++;
				next if grep { $_ eq $allele_id } qw(0 N P);
				push @rows, [ $id, $allele_id ];
			}
		}
		return \@rows;
	}

	sub _get_tag_rows {
		my ( $self, $qry ) = @_;
		$self->{'tag_queries'}++;
		my $exclude = $qry =~ /AND\ complete/x;
		my @rows;
		foreach my $id ( @{ $self->{'selected_ids'} } ) {
			my $tags = $self->{'tags'}->{$id} // [];
			foreach my $tag ( sort { $a->{'id'} <=> $b->{'id'} } @$tags ) {
				next if $exclude && !$tag->{'complete'};
				push @rows, { %$tag, isolate_id => $id };
			}
		}
		return \@rows;
	}

	sub do {
		my ( $self, $qry ) = @_;
		return 1 if $qry =~ /\AANALYZE\ /x;
		if ( $qry =~ /\ADROP\ TABLE/x ) {
			delete $self->{'selected_ids'};
			return 1;
		}
		die "Unexpected statement: $qry";
	}
}
{

	package TestContigManager;

	sub get_contig_fragment {
		my ( $self, $args ) = @_;
		$self->{'calls'}++;
		return { seq => $self->{'sequences'}->{ $args->{'seqbin_id'} } };
	}
}

sub make_provider {
	my $locus = bless {
		sequences => {
			1 => 'ATGAAA',
			2 => 'ATGGAA'
		},
		calls => {}
	  },
	  'TestLocus';
	my $datastore = bless {
		isolates     => [ 1, 2, 3, 4 ],
		locus        => $locus,
		designations => {
			1 => ['1'],
			2 => ['1'],
			3 => [ '0', 'N', 'P' ]
		},
		tags => {
			1 => [
				{
					id        => 101,
					seqbin_id => 1001,
					start_pos => 1,
					end_pos   => 6,
					complete  => 1,
					reverse   => 0
				}
			],
			3 => [
				{
					id        => 102,
					seqbin_id => 1002,
					start_pos => 1,
					end_pos   => 6,
					complete  => 1,
					reverse   => 0
				},
				{
					id        => 103,
					seqbin_id => 1003,
					start_pos => 1,
					end_pos   => 6,
					complete  => 0,
					reverse   => 0
				}
			]
		}
	  },
	  'TestDatastore';
	my $contig_manager = bless {
		sequences => {
			1001 => 'ATGGAA',
			1002 => 'ATGAAA',
			1003 => 'ATG'
		},
		calls => 0
	  },
	  'TestContigManager';
	my $provider = BIGSdb::IsolateSequenceDataset->new(
		{
			db            => $datastore,
			datastore     => $datastore,
			contigManager => $contig_manager,
			view          => 'isolates'
		}
	);
	return ( $provider, $datastore, $contig_manager );
}
subtest 'Prefer designated sequences' => sub {
	my ( $provider, $datastore, $contig_manager ) = make_provider();
	my $dataset = $provider->get_dataset(
		'test_locus',
		[ 1, 2, 3, 4 ],
		{
			source              => 'designation',
			exclude_incompletes => 1
		}
	);
	is( $dataset->{'selected_isolate_count'}, 4, 'Four selected isolates' );
	is( $dataset->{'excluded_isolate_count'}, 1, 'One isolate excluded' );
	is_deeply(
		$dataset->{'counts'},
		{
			distinct_sequences   => 1,
			sequence_occurrences => 3,
			isolate_count        => 3,
			source_counts        => {
				designation => 2,
				seqbin      => 1
			}
		},
		'Designations preferred with tagged sequence fallback'
	);
	is( $datastore->{'locus'}->{'calls'}->{'1'}, 1, 'Shared allele sequence retrieved only once' );
	is( $contig_manager->{'calls'},              1, 'Unnecessary tagged sequence retrieval avoided' );
};
subtest 'Prefer tagged sequences' => sub {
	my ($provider) = make_provider();
	my $dataset = $provider->get_dataset(
		'test_locus',
		[ 1, 2, 3 ],
		{
			source              => 'seqbin',
			exclude_incompletes => 1
		}
	);
	is_deeply(
		$dataset->{'counts'},
		{
			distinct_sequences   => 2,
			sequence_occurrences => 3,
			isolate_count        => 3,
			source_counts        => {
				designation => 1,
				seqbin      => 2
			}
		},
		'Tagged sequences preferred with designation fallback'
	);
};
subtest 'Include multiple tagged sequences' => sub {
	my ($provider) = make_provider();
	my $dataset = $provider->get_dataset(
		'test_locus',
		[3],
		{
			source              => 'seqbin',
			exclude_incompletes => 0
		}
	);
	is( $dataset->{'counts'}->{'sequence_occurrences'}, 2, 'Both sequence tags included' );
	is( $dataset->{'counts'}->{'isolate_count'},        1, 'Multiple tags represent one isolate' );
};
subtest 'Reject inaccessible isolates' => sub {
	my ( $provider, $datastore, $contig_manager ) = make_provider();
	my $dataset = $provider->get_dataset( 'test_locus', [ 1, 999 ], {} );
	ok( $dataset->{'error'}, 'Inaccessible isolate rejected' );
	is( $contig_manager->{'calls'}, 0, 'No sequence retrieval performed' );
};
subtest 'Deduplicate isolate selection' => sub {
	my ($provider) = make_provider();
	my $dataset = $provider->get_dataset( 'test_locus', [ 1, 1, 2 ], {} );
	is( $dataset->{'selected_isolate_count'},           2, 'Duplicate isolate identifiers removed' );
	is( $dataset->{'counts'}->{'sequence_occurrences'}, 2, 'Duplicate selection does not inflate weights' );
};
subtest 'Do not mix peptide and nucleotide sequences' => sub {
	my ( $provider, $datastore, $contig_manager ) = make_provider();
	$datastore->{'data_type'} = 'peptide';
	$datastore->{'locus'}->{'sequences'}->{'1'} = 'MKA';
	my $dataset = $provider->get_dataset( 'test_locus', [ 1, 3 ], { source => 'seqbin' } );
	is( $dataset->{'counts'}->{'sequence_occurrences'}, 1, 'Only designated peptide sequence included' );
	is( $contig_manager->{'calls'},                     0, 'No nucleotide tags retrieved for peptide locus' );
	is( $datastore->{'tag_queries'} // 0,               0, 'Tag metadata not retrieved for peptide loci' );
};
subtest 'Bulk sequence metadata retrieval' => sub {
	my ( $provider, $datastore, $contig_manager ) = make_provider();
	my $dataset = $provider->get_dataset(
		'test_locus',
		[ 1, 2, 3, 4 ],
		{
			source              => 'designation',
			exclude_incompletes => 1
		}
	);
	is( $datastore->{'designation_queries'},            1, 'Single bulk designation query' );
	is( $datastore->{'tag_queries'},                    1, 'Single bulk tag metadata query' );
	is( $contig_manager->{'calls'},                     1, 'Only required tagged fragment retrieved' );
	is( $dataset->{'counts'}->{'sequence_occurrences'}, 3, 'Acquisition semantics unchanged' );
};
subtest 'Bulk query count independent of isolate count' => sub {
	my ( $provider, $datastore ) = make_provider();
	my @ids = 1 .. 10_000;
	$datastore->{'isolates'} = \@ids;
	$datastore->{'tags'}     = {};
	foreach my $id (@ids) {
		$datastore->{'designations'}->{$id} = ['1'];
	}
	my $dataset = $provider->get_dataset( 'test_locus', \@ids, {} );
	is( $datastore->{'designation_queries'},            1,      'One designation query for 10,000 isolates' );
	is( $datastore->{'tag_queries'},                    1,      'One tag metadata query for 10,000 isolates' );
	is( $datastore->{'locus'}->{'calls'}->{'1'},        1,      'External allele retrieved once' );
	is( $dataset->{'counts'}->{'sequence_occurrences'}, 10_000, 'All sequence occurrences retained' );
	is( $dataset->{'counts'}->{'distinct_sequences'},   1,      'Identical sequences grouped' );
	ok( !exists $datastore->{'selected_ids'}, 'Temporary selection table removed' );
};
done_testing;
