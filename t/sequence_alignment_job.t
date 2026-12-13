#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use Storable qw(dclone);
use BIGSdb::Offline::Services::SequenceAlignment;
use Log::Log4perl qw(:easy);
Log::Log4perl->easy_init($OFF);
{

	package MockAlignmentJobManager;

	sub get_job_data {
		my ( $self, $job_id, $key ) = @_;
		return $self->{'data'}->{$job_id}->{$key};
	}

	sub update_job_status {
		my ( $self, $job_id, $status ) = @_;
		push @{ $self->{'stages'} }, $status->{'stage'};
		return;
	}

	sub set_job_data_batch {
		my ( $self, $job_id, $data ) = @_;
		die "Simulated storage failure\n" if $self->{'fail_storage'};
		foreach my $key ( keys %$data ) {
			$self->{'data'}->{$job_id}->{$key} = $data->{$key};
		}
		return;
	}
}

sub make_plugin {
	my ($records) = @_;
	my $manager = bless {
		data   => { test_job => { input => $records } },
		stages => []
	  },
	  'MockAlignmentJobManager';
	return bless {
		jobManager => $manager,
		config     => {}
	  },
	  'BIGSdb::Offline::Services::SequenceAlignment';
}
subtest 'Sequence alignment service attributes' => sub {
	my $service    = BIGSdb::Offline::Services::SequenceAlignment->new( {} );
	my $attributes = $service->get_attributes;
	isa_ok( $service, 'BIGSdb::Offline::Service' );
	ok( !$service->isa('BIGSdb::Plugin'), 'Service is not a web plugin' );
	ok( !$service->can('run'),            'No direct web execution method' );
	is( $attributes->{'name'},     'Sequence alignment',   'Service name retained' );
	is( $attributes->{'requires'}, 'aligner,offline_jobs', 'Service declares computational dependencies' );
	ok( !exists $attributes->{'internal_job'}, 'Internal plugin attribute no longer required' );
};
subtest 'Successful DNA alignment job' => sub {
	my $records  = [ { id => '1', sequence => 'ACGT' }, { id => '2', sequence => 'AGT' } ];
	my $original = dclone($records);
	my $plugin   = make_plugin($records);
	{
		no warnings 'redefine';
		local *BIGSdb::Offline::Services::SequenceAlignment::align_sequences = sub {
			return [ { id => '1', sequence => 'ACGT' }, { id => '2', sequence => 'A-GT' } ];
		};
		$plugin->run_job(
			'test_job',
			{
				data_type    => 'DNA',
				input_digest => 'example_digest'
			}
		);
	}
	my $manager = $plugin->{'jobManager'};
	my $data    = $manager->{'data'}->{'test_job'};
	is_deeply( $records, $original, 'Original input unchanged' );
	is_deeply(
		$manager->{'stages'},
		[ 'Preparing sequences', 'Aligning sequences', 'Calculating site statistics', 'Saving results' ],
		'Expected processing stages'
	);
	is( scalar @{ $data->{'alignment'} },  2, 'Two aligned records' );
	is( scalar @{ $data->{'site_stats'} }, 4, 'Four alignment positions' );
	is_deeply(
		$data->{'metadata'},
		{
			data_type        => 'DNA',
			record_count     => 2,
			alignment_length => 4,
			input_digest     => 'example_digest'
		},
		'Correct alignment metadata'
	);
	ok( !exists $data->{'unique_site_stats'}, 'No additional weighting resource for ordinary allele alignment' );
};
subtest 'Peptide alignment job' => sub {
	my $plugin = make_plugin( [ { id => '1', sequence => 'MAK' }, { id => '2', sequence => 'MK' } ] );
	{
		no warnings 'redefine';
		local *BIGSdb::Offline::Services::SequenceAlignment::align_sequences = sub {
			return [ { id => '1', sequence => 'MAK' }, { id => '2', sequence => 'M-K' } ];
		};
		$plugin->run_job( 'test_job', { data_type => 'peptide' } );
	}
	my $data = $plugin->{'jobManager'}->{'data'}->{'test_job'};
	is( $data->{'metadata'}->{'data_type'},        'peptide', 'Peptide data type retained' );
	is( $data->{'metadata'}->{'alignment_length'}, 3,         'Correct peptide alignment length' );
};
subtest 'Missing input' => sub {
	my $plugin = make_plugin(undef);
	eval { $plugin->run_job( 'test_job', { data_type => 'DNA' } ); };
	isa_ok( $@, 'BIGSdb::Exception::Plugin' );
};
subtest 'Invalid data type' => sub {
	my $plugin = make_plugin( [ { id => '1', sequence => 'ACGT' } ] );
	eval { $plugin->run_job( 'test_job', { data_type => 'invalid' } ); };
	isa_ok( $@, 'BIGSdb::Exception::Plugin' );
};
subtest 'Sequence count limit' => sub {
	my $plugin = make_plugin( [ { id => '1', sequence => 'ACGT' }, { id => '2', sequence => 'ACGT' } ] );
	$plugin->{'config'}->{'sequence_alignment_max_sequences'} = 1;
	eval { $plugin->run_job( 'test_job', { data_type => 'DNA' } ); };
	isa_ok( $@, 'BIGSdb::Exception::Plugin' );
};
subtest 'Total residue limit' => sub {
	my $plugin = make_plugin( [ { id => '1', sequence => 'ACGT' } ] );
	$plugin->{'config'}->{'sequence_alignment_max_residues'} = 3;
	eval { $plugin->run_job( 'test_job', { data_type => 'DNA' } ); };
	isa_ok( $@, 'BIGSdb::Exception::Plugin' );
};
subtest 'Aligner failure' => sub {
	my $plugin = make_plugin( [ { id => '1', sequence => 'ACGT' }, { id => '2', sequence => 'AGT' } ] );
	{
		no warnings 'redefine';
		local *BIGSdb::Offline::Services::SequenceAlignment::align_sequences = sub {
			die "Simulated aligner failure\n";
		};
		eval { $plugin->run_job( 'test_job', { data_type => 'DNA' } ); };
		isa_ok( $@, 'BIGSdb::Exception::Plugin' );
	}
	my $data = $plugin->{'jobManager'}->{'data'}->{'test_job'};
	ok( !exists $data->{'alignment'},  'No alignment stored' );
	ok( !exists $data->{'site_stats'}, 'No statistics stored' );
};
subtest 'Result storage failure' => sub {
	my $plugin = make_plugin( [ { id => '1', sequence => 'ACGT' } ] );
	$plugin->{'jobManager'}->{'fail_storage'} = 1;
	{
		no warnings 'redefine';
		local *BIGSdb::Offline::Services::SequenceAlignment::align_sequences = sub {
			return [ { id => '1', sequence => 'ACGT' } ];
		};
		eval { $plugin->run_job( 'test_job', { data_type => 'DNA' } ); };
		isa_ok( $@, 'BIGSdb::Exception::Plugin' );
	}
	my $data = $plugin->{'jobManager'}->{'data'}->{'test_job'};
	ok( !exists $data->{'alignment'}, 'No partial alignment result' );
	ok( !exists $data->{'metadata'},  'No partial metadata result' );
};
subtest 'Translation and protein grouping job' => sub {
	my $plugin = make_plugin(
		[
			{ id => '1', sequence => 'ATGAAAGCTTAA' },
			{ id => '2', sequence => 'ATGAAGGCTTAA' },
			{ id => '3', sequence => 'ATGAAAGTTTAA' }
		]
	);
	$plugin->run_job(
		'test_job',
		{
			operation         => 'translate',
			data_type         => 'DNA',
			orf               => 1,
			translation_table => 11
		}
	);
	my $data = $plugin->{'jobManager'}->{'data'}->{'test_job'};
	is( scalar @{ $data->{'protein_groups'} },                 2,         'Two distinct proteins' );
	is( scalar @{ $data->{'alignment'} },                      2,         'Two protein alignment records' );
	is( $data->{'protein_groups'}->[0]->{'sequence'},          'MKA',     'Correct dominant protein' );
	is( $data->{'protein_groups'}->[0]->{'weight'},            2,         'Identical proteins grouped' );
	is( $data->{'summary'}->{'allele_count'},                  3,         'Three allele definitions' );
	is( $data->{'metadata'}->{'data_type'},                    'peptide', 'Peptide result type' );
	is( $data->{'metadata'}->{'translation_table'},            11,        'Correct codon table' );
	is( $data->{'site_stats'}->[2]->{'sequence_count'},        3,         'Allele-weighted statistics' );
	is( $data->{'unique_site_stats'}->[2]->{'sequence_count'}, 2,         'Unique-protein-weighted statistics' );
	ok( !exists $data->{'sequence_site_stats'}, 'Existing allele translation resource structure retained' );
};
subtest 'Variable-length protein alignment' => sub {
	my $plugin = make_plugin( [ { id => '1', sequence => 'ATGAAAGCT' }, { id => '2', sequence => 'ATGAAA' } ] );
	{
		no warnings 'redefine';
		local *BIGSdb::Offline::Services::SequenceAlignment::align_protein_sequences = sub {
			my ($records) = @_;
			is( scalar @$records, 2, 'Distinct proteins passed to aligner' );
			return [ map { +{ %$_, sequence => length( $_->{'sequence'} ) == 2 ? 'MK-' : $_->{'sequence'} } }
				  @$records ];
		};
		$plugin->run_job(
			'test_job',
			{
				operation => 'translate',
				data_type => 'DNA'
			}
		);
	}
	my $data = $plugin->{'jobManager'}->{'data'}->{'test_job'};
	is( $data->{'metadata'}->{'alignment_length'}, 3, 'Correct alignment length' );
	is( $data->{'site_stats'}->[2]->{'gap_count'}, 1, 'Protein alignment gap counted' );
};
subtest 'Empty protein excluded from alignment' => sub {
	my $plugin = make_plugin(
		[ { id => '1', sequence => 'ATGAAA' }, { id => '2', sequence => 'TAA' }, { id => '3', sequence => 'AT' } ] );
	$plugin->run_job(
		'test_job',
		{
			operation => 'translate',
			data_type => 'DNA'
		}
	);
	my $data = $plugin->{'jobManager'}->{'data'}->{'test_job'};
	is( scalar @{ $data->{'protein_groups'} },           2, 'Empty protein group retained' );
	is( scalar @{ $data->{'alignment'} },                1, 'Only non-empty protein aligned' );
	is( $data->{'summary'}->{'empty_translation_count'}, 2, 'Two empty translations' );
	is( $data->{'summary'}->{'translated_allele_count'}, 1, 'One non-empty translation' );
	is( scalar @{ $data->{'translation_stats'} },        3, 'All alleles represented in statistics' );
};
subtest 'All translations empty' => sub {
	my $plugin = make_plugin( [ { id => '1', sequence => 'TAA' }, { id => '2', sequence => 'AT' } ] );
	$plugin->run_job(
		'test_job',
		{
			operation => 'translate',
			data_type => 'DNA'
		}
	);
	my $data = $plugin->{'jobManager'}->{'data'}->{'test_job'};
	is_deeply( $data->{'alignment'},  [], 'No protein alignment' );
	is_deeply( $data->{'site_stats'}, [], 'No position statistics' );
	is( $data->{'summary'}->{'empty_translation_count'}, 2, 'Both translations empty' );
};
subtest 'Alternative genetic code' => sub {
	my $plugin = make_plugin( [ { id => '1', sequence => 'ATGTGA' } ] );
	$plugin->run_job(
		'test_job',
		{
			operation         => 'translate',
			data_type         => 'DNA',
			translation_table => 4
		}
	);
	my $data = $plugin->{'jobManager'}->{'data'}->{'test_job'};
	is( $data->{'protein_groups'}->[0]->{'sequence'}, 'MW', 'Alternative genetic code respected' );
	is( $data->{'metadata'}->{'translation_table'},   4,    'Genetic code recorded' );
};
subtest 'Invalid computational operation' => sub {
	my $plugin = make_plugin( [ { id => '1', sequence => 'ATG' } ] );
	eval { $plugin->run_job( 'test_job', { operation => 'invalid' } ); };
	isa_ok( $@, 'BIGSdb::Exception::Plugin' );
};
subtest 'Weighted isolate sequence alignment' => sub {
	my $plugin = make_plugin(
		[
			{
				id       => 'sequence_1',
				sequence => 'ACGT',
				weight   => 9
			},
			{
				id       => 'sequence_2',
				sequence => 'AGT',
				weight   => 1
			}
		]
	);
	{
		no warnings 'redefine';
		local *BIGSdb::Offline::Services::SequenceAlignment::align_sequences = sub {
			my ($records) = @_;
			return [ { %{ $records->[0] }, sequence => 'ACGT' }, { %{ $records->[1] }, sequence => 'A-GT' } ];
		};
		$plugin->run_job(
			'test_job',
			{
				data_type    => 'DNA',
				dataset_type => 'isolate_sequences'
			}
		);
	}
	my $data = $plugin->{'jobManager'}->{'data'}->{'test_job'};
	is( $data->{'alignment'}->[0]->{'weight'},                 9,   'Occurrence weight retained in alignment' );
	is( $data->{'site_stats'}->[1]->{'sequence_count'},        10,  'Occurrence-weighted sequence count' );
	is( $data->{'site_stats'}->[1]->{'gap_proportion'},        0.1, 'Occurrence-weighted gap proportion' );
	is( $data->{'unique_site_stats'}->[1]->{'sequence_count'}, 2,   'Distinct-sequence count' );
	is( $data->{'unique_site_stats'}->[1]->{'gap_proportion'}, 0.5, 'Distinct-sequence-weighted gap proportion' );
	is( $data->{'metadata'}->{'sequence_occurrence_count'},    10,  'Occurrence count recorded in metadata' );
};
subtest 'Three protein weighting modes' => sub {
	my $plugin = make_plugin(
		[
			{
				id       => 'sequence_1',
				sequence => 'ATGAAA',
				weight   => 90
			},
			{
				id       => 'sequence_2',
				sequence => 'ATGAAG',
				weight   => 9
			},
			{
				id       => 'sequence_3',
				sequence => 'ATGGAA',
				weight   => 1
			}
		]
	);
	$plugin->run_job(
		'test_job',
		{
			operation         => 'translate',
			data_type         => 'DNA',
			dataset_type      => 'isolate_sequences',
			translation_table => 11
		}
	);
	my $data = $plugin->{'jobManager'}->{'data'}->{'test_job'};
	is( scalar @{ $data->{'alignment'} }, 2, 'Two distinct proteins' );
	is_deeply( $data->{'site_stats'}->[1]->{'counts'}, { K => 99, E => 1 }, 'Occurrence-weighted residue counts' );
	is_deeply(
		$data->{'sequence_site_stats'}->[1]->{'counts'},
		{ K => 2, E => 1 },
		'Distinct nucleotide sequence-weighted counts'
	);
	is_deeply( $data->{'unique_site_stats'}->[1]->{'counts'}, { K => 1, E => 1 }, 'Distinct protein-weighted counts' );
	is( $data->{'summary'}->{'distinct_sequence_count'},     3,   'Three distinct nucleotide sequences' );
	is( $data->{'summary'}->{'sequence_occurrence_count'},   100, 'One hundred sequence occurrences' );
	is( $data->{'summary'}->{'translated_occurrence_count'}, 100, 'All occurrences translated' );
};
subtest 'Weighted empty translations' => sub {
	my $plugin = make_plugin(
		[
			{
				id       => 'sequence_1',
				sequence => 'ATGAAA',
				weight   => 90
			},
			{
				id       => 'sequence_2',
				sequence => 'TAA',
				weight   => 10
			}
		]
	);
	$plugin->run_job(
		'test_job',
		{
			operation    => 'translate',
			data_type    => 'DNA',
			dataset_type => 'isolate_sequences'
		}
	);
	my $data    = $plugin->{'jobManager'}->{'data'}->{'test_job'};
	my $summary = $data->{'summary'};
	is( $summary->{'sequence_occurrence_count'},        100, 'All occurrences counted' );
	is( $summary->{'empty_occurrence_count'},           10,  'Ten empty translation occurrences' );
	is( $summary->{'empty_sequence_count'},             1,   'One distinct sequence with empty translation' );
	is( $data->{'site_stats'}->[0]->{'sequence_count'}, 90,  'Empty translations excluded from weighted alignment' );
	is( $data->{'sequence_site_stats'}->[0]->{'sequence_count'}, 1, 'One distinct translated nucleotide sequence' );
};
subtest 'Invalid sequence occurrence weights' => sub {
	foreach my $weight ( 0, -1, 1.5, 'invalid' ) {
		my $plugin = make_plugin(
			[
				{
					id       => 'sequence_1',
					sequence => 'ATG',
					weight   => $weight
				}
			]
		);
		eval { $plugin->run_job( 'test_job', { data_type => 'DNA', dataset_type => 'isolate_sequences' } ); };
		isa_ok( $@, 'BIGSdb::Exception::Plugin' );
	}
};
subtest 'Alignment limits exclude occurrence multiplicity' => sub {
	my $plugin = make_plugin(
		[
			{
				id       => 'sequence_1',
				sequence => 'ATG',
				weight   => 100_000
			}
		]
	);
	$plugin->{'config'}->{'sequence_alignment_max_sequences'} = 1;
	$plugin->{'config'}->{'sequence_alignment_max_residues'}  = 3;
	$plugin->run_job(
		'test_job',
		{
			data_type    => 'DNA',
			dataset_type => 'isolate_sequences'
		}
	);
	my $data = $plugin->{'jobManager'}->{'data'}->{'test_job'};
	is( $data->{'site_stats'}->[0]->{'sequence_count'},
		100_000, 'Large occurrence count does not exceed alignment limit' );
	is( scalar @{ $data->{'alignment'} }, 1, 'Only one sequence submitted for alignment' );
};
done_testing;
