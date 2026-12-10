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
		my ($self) = @_;
		return $self->{'isolates'};
	}

	sub get_locus_info {
		my ($self) = @_;
		return { data_type => $self->{'data_type'} // 'DNA' };
	}

	sub get_locus {
		my ($self) = @_;
		return $self->{'locus'};
	}

	sub get_allele_ids {
		my ( $self, $isolate_id ) = @_;
		return $self->{'designations'}->{$isolate_id} // [];
	}

	sub get_allele_sequence {
		my ( $self, $isolate_id ) = @_;
		return $self->{'tags'}->{$isolate_id} // [];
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
};
done_testing;
