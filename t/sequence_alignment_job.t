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
done_testing;
