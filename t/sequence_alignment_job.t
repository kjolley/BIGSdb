#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use Storable      qw(dclone);
use Log::Log4perl qw(:easy);
Log::Log4perl->easy_init($OFF);
use BIGSdb::Plugins::SequenceAlignment;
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
	  'BIGSdb::Plugins::SequenceAlignment';
}
subtest 'Internal plugin attributes' => sub {
	my $plugin     = make_plugin( [] );
	my $attributes = $plugin->get_attributes;
	ok( $attributes->{'internal_job'}, 'Internal job attribute set' );
	is( $attributes->{'module'},  'SequenceAlignment', 'Correct module name' );
	is( $attributes->{'section'}, q(),                 'No interactive section' );
};
subtest 'Successful DNA alignment job' => sub {
	my $records  = [ { id => '1', sequence => 'ACGT' }, { id => '2', sequence => 'AGT' } ];
	my $original = dclone($records);
	my $plugin   = make_plugin($records);
	{
		no warnings 'redefine';
		local *BIGSdb::Plugins::SequenceAlignment::align_sequences = sub {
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
};
subtest 'Peptide alignment job' => sub {
	my $plugin = make_plugin( [ { id => '1', sequence => 'MAK' }, { id => '2', sequence => 'MK' } ] );
	{
		no warnings 'redefine';
		local *BIGSdb::Plugins::SequenceAlignment::align_sequences = sub {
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
		local *BIGSdb::Plugins::SequenceAlignment::align_sequences = sub {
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
		local *BIGSdb::Plugins::SequenceAlignment::align_sequences = sub {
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
};
subtest 'Variable-length protein alignment' => sub {
	my $plugin = make_plugin( [ { id => '1', sequence => 'ATGAAAGCT' }, { id => '2', sequence => 'ATGAAA' } ] );
	{
		no warnings 'redefine';
		local *BIGSdb::Plugins::SequenceAlignment::align_protein_sequences = sub {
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
done_testing;
