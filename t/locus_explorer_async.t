#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use CGI;
use Log::Log4perl qw(:easy);
use BIGSdb::Plugins::LocusExplorer;
use BIGSdb::SequenceAnalysis qw(get_site_stats);
Log::Log4perl->easy_init($OFF);
{

	package MockAsyncJobManager;

	sub get_job {
		my ( $self, $job_id ) = @_;
		return $self->{'jobs'}->{$job_id};
	}

	sub get_job_params {
		my ( $self, $job_id ) = @_;
		return $self->{'params'}->{$job_id};
	}

	sub find_reusable_jobs {
		my ($self) = @_;
		return $self->{'reusable_jobs'} // [];
	}

	sub job_data_exists {
		my ( $self, $job_id, $key ) = @_;
		return exists $self->{'data'}->{$job_id}->{$key};
	}

	sub get_job_data {
		my ( $self, $job_id, $key ) = @_;
		return $self->{'data'}->{$job_id}->{$key};
	}
}
{

	package MockAsyncDatastore;

	sub get_locus_list {
		return ( ['test_locus'], {} );
	}
}
{

	package MockAsyncLocusExplorer;
	use parent qw(BIGSdb::Plugins::LocusExplorer);

	sub get_analysis_owner {
		my ($self) = @_;
		return $self->{'analysis_owner'};
	}

	sub get_set_id {
		return;
	}

	sub _print_variation_results {
		my ( $self, $locus, $records, $options ) = @_;
		$self->{'rendered_job'} = $options->{'job_id'};
		return;
	}

	sub _print_alignment_wait {
		my ( $self, $job_id, $count ) = @_;
		$self->{'waiting_job'} = $job_id;
		return;
	}
}

sub make_plugin {
	my $job_id  = 'BIGSdb_12345';
	my $manager = bless {
		jobs => {
			$job_id => {
				id           => $job_id,
				module       => 'SequenceAlignment',
				dbase_config => 'test_db',
				username     => 'test_user',
				status       => 'finished'
			}
		},
		params => {
			$job_id => {
				locus        => 'test_locus',
				owner_type   => 'user',
				input_digest => 'test_digest'
			}
		}
	  },
	  'MockAsyncJobManager';
	return bless {
		instance       => 'test_db',
		username       => 'test_user',
		analysis_owner => {
			type     => 'user',
			username => 'test_user'
		},
		jobManager => $manager,
		datastore  => bless( {}, 'MockAsyncDatastore' ),
		cgi        => CGI->new( {} )
	  },
	  'MockAsyncLocusExplorer';
}

sub make_reusable_plugin {
	my ($status) = @_;
	my $plugin   = make_plugin();
	my $job_id   = 'BIGSdb_12345';
	my $manager  = $plugin->{'jobManager'};
	$manager->{'reusable_jobs'}               = [$job_id];
	$manager->{'jobs'}->{$job_id}->{'status'} = $status;
	$manager->{'data'}->{$job_id}             = {
		alignment  => [ { id => '1', sequence => 'ACGT' }, { id => '2', sequence => 'A-GT' } ],
		site_stats => [ { position => 1 }, { position => 2 }, { position => 3 }, { position => 4 } ]
	};
	return $plugin;
}
subtest 'Reuse completed alignment' => sub {
	my $plugin     = make_reusable_plugin('finished');
	my $submission = { parameters => { input_digest => 'test_digest' } };
	ok( $plugin->_reuse_alignment( $submission, 2 ), 'Completed alignment reused' );
	is( $plugin->{'rendered_job'}, 'BIGSdb_12345', 'Existing results rendered' );
	ok( !defined $plugin->{'waiting_job'}, 'No waiting interface required' );
};
subtest 'Reuse running alignment' => sub {
	my $plugin     = make_reusable_plugin('started');
	my $submission = { parameters => { input_digest => 'test_digest' } };
	ok( $plugin->_reuse_alignment( $submission, 2 ), 'Running alignment reused' );
	is( $plugin->{'waiting_job'}, 'BIGSdb_12345', 'Existing job monitored' );
	ok( !defined $plugin->{'rendered_job'}, 'No premature result rendering' );
};
subtest 'Reuse queued alignment' => sub {
	my $plugin     = make_reusable_plugin('submitted');
	my $submission = { parameters => { input_digest => 'test_digest' } };
	ok( $plugin->_reuse_alignment( $submission, 2 ), 'Queued alignment reused' );
	is( $plugin->{'waiting_job'}, 'BIGSdb_12345', 'Existing queued job monitored' );
};
subtest 'Do not reuse incomplete alignment' => sub {
	my $plugin = make_reusable_plugin('finished');
	delete $plugin->{'jobManager'}->{'data'}->{'BIGSdb_12345'}->{'site_stats'};
	my $submission = { parameters => { input_digest => 'test_digest' } };
	ok( !$plugin->_reuse_alignment( $submission, 2 ), 'Incomplete alignment rejected' );
	ok( !defined $plugin->{'rendered_job'},           'Incomplete results not rendered' );
};
subtest 'Do not reuse different sequence snapshot' => sub {
	my $plugin     = make_reusable_plugin('finished');
	my $submission = { parameters => { input_digest => 'different_digest' } };
	ok( !$plugin->_reuse_alignment( $submission, 2 ), 'Different input digest rejected' );
};
subtest 'Do not reuse unauthorised alignment' => sub {
	my $plugin = make_reusable_plugin('finished');
	$plugin->{'analysis_owner'} = {
		type     => 'user',
		username => 'other_user'
	};
	my $submission = { parameters => { input_digest => 'test_digest' } };
	ok( !$plugin->_reuse_alignment( $submission, 2 ), 'Unauthorised alignment rejected' );
};
subtest 'Do not reuse failed alignment' => sub {
	my $plugin     = make_reusable_plugin('failed');
	my $submission = { parameters => { input_digest => 'test_digest' } };
	ok( !$plugin->_reuse_alignment( $submission, 2 ), 'Failed alignment rejected' );
};
subtest 'No reusable alignment' => sub {
	my $plugin     = make_plugin();
	my $submission = { parameters => { input_digest => 'test_digest' } };
	ok( !$plugin->_reuse_alignment( $submission, 2 ), 'No reusable job found' );
};
## no critic (Subroutines::ProtectPrivateSubs)
subtest 'Authorised alignment task' => sub {
	my $plugin = make_plugin();
	my $task   = $plugin->_get_authorised_alignment_job('BIGSdb_12345');
	ok( $task, 'Authorised task retrieved' );
	is( $task->{'job'}->{'status'}, 'finished', 'Correct status' );
};
subtest 'Invalid job identifier' => sub {
	my $plugin = make_plugin();
	ok( !$plugin->_get_authorised_alignment_job('../invalid'), 'Invalid identifier rejected' );
};
subtest 'Cross-database access' => sub {
	my $plugin = make_plugin();
	$plugin->{'instance'} = 'other_db';
	ok( !$plugin->_get_authorised_alignment_job('BIGSdb_12345'), 'Cross-database access rejected' );
};
subtest 'Cross-user access' => sub {
	my $plugin = make_plugin();
	$plugin->{'username'} = 'other_user';
	ok( !$plugin->_get_authorised_alignment_job('BIGSdb_12345'), 'Cross-user access rejected' );
};
subtest 'Different analysis owner' => sub {
	my $plugin = make_plugin();
	$plugin->{'analysis_owner'} = {
		type     => 'user',
		username => 'other_user'
	};
	ok( !$plugin->_get_authorised_alignment_job('BIGSdb_12345'), 'Different analysis owner rejected' );
};
subtest 'Inaccessible locus' => sub {
	my $plugin = make_plugin();
	$plugin->{'jobManager'}->{'params'}->{'BIGSdb_12345'}->{'locus'} =
	  'other_locus';
	ok( !$plugin->_get_authorised_alignment_job('BIGSdb_12345'), 'Inaccessible locus rejected' );
};
subtest 'Wrong job module' => sub {
	my $plugin = make_plugin();
	$plugin->{'jobManager'}->{'jobs'}->{'BIGSdb_12345'}->{'module'} =
	  'GenomeComparator';
	ok( !$plugin->_get_authorised_alignment_job('BIGSdb_12345'), 'Unrelated job rejected' );
};
subtest 'Expired task' => sub {
	my $plugin = make_plugin();
	delete $plugin->{'jobManager'}->{'jobs'}->{'BIGSdb_12345'};
	ok( !$plugin->_get_authorised_alignment_job('BIGSdb_12345'), 'Expired task rejected' );
};
subtest 'Alignment input digest' => sub {
	my $plugin  = make_plugin();
	my $context = {
		locus      => 'test_locus',
		locus_info => { data_type => 'DNA' }
	};
	my $records = [ { id => '1', sequence => 'ACGT' }, { id => '2', sequence => 'AGT' } ];
	my $digest  = $plugin->_get_alignment_digest( $context, $records );
	like( $digest, qr/\A[0-9a-f]{64}\z/x, 'SHA-256 digest' );
	is( $plugin->_get_alignment_digest( $context, $records ), $digest, 'Deterministic digest' );
	$records->[1]->{'sequence'} = 'ACT';
	isnt( $plugin->_get_alignment_digest( $context, $records ), $digest, 'Sequence modification changes digest' );
};
subtest 'Anonymous alignment ownership' => sub {
	my $plugin  = make_plugin();
	my $job_id  = 'BIGSdb_12345';
	my $manager = $plugin->{'jobManager'};
	delete $plugin->{'username'};
	delete $manager->{'jobs'}->{$job_id}->{'username'};
	$manager->{'params'}->{$job_id}->{'owner_type'}   = 'session';
	$manager->{'params'}->{$job_id}->{'owner_digest'} = 'a' x 64;
	$plugin->{'analysis_owner'}                       = {
		type   => 'session',
		digest => 'a' x 64
	};
	ok( $plugin->_get_authorised_alignment_job($job_id), 'Matching anonymous session authorised' );
	$plugin->{'analysis_owner'}->{'digest'} = 'b' x 64;
	ok( !$plugin->_get_authorised_alignment_job($job_id), 'Different anonymous session rejected' );
	delete $plugin->{'analysis_owner'};
	ok( !$plugin->_get_authorised_alignment_job($job_id), 'Missing session rejected' );
};
subtest 'Legacy alignment ownership' => sub {
	my $plugin = make_plugin();
	delete $plugin->{'jobManager'}->{'params'}->{'BIGSdb_12345'}->{'owner_type'};
	ok( !$plugin->_get_authorised_alignment_job('BIGSdb_12345'), 'Legacy ownership metadata rejected' );
};
subtest 'Protein analysis fingerprint' => sub {
	my $plugin  = make_plugin();
	my $context = {
		locus      => 'test_locus',
		locus_info => { data_type => 'DNA' }
	};
	my $records    = [ { id => '1', sequence => 'ATGAAA' }, { id => '2', sequence => 'ATGAAG' } ];
	my $dna_digest = $plugin->_get_alignment_digest( $context, $records );
	my $options    = {
		operation         => 'translate',
		orf               => 1,
		translation_table => 11
	};
	my $protein_digest = $plugin->_get_alignment_digest( $context, $records, $options );
	isnt( $protein_digest, $dna_digest, 'Protein and nucleotide fingerprints differ' );
	is( $plugin->_get_alignment_digest( $context, $records, $options ),
		$protein_digest, 'Protein fingerprint deterministic' );
	$options->{'translation_table'} = 4;
	isnt( $plugin->_get_alignment_digest( $context, $records, $options ),
		$protein_digest, 'Genetic code changes fingerprint' );
	$options->{'translation_table'} = 11;
	$options->{'orf'}               = 2;
	isnt( $plugin->_get_alignment_digest( $context, $records, $options ),
		$protein_digest, 'Reading frame changes fingerprint' );
};
subtest 'Nucleotide fingerprint compatibility' => sub {
	my $plugin  = make_plugin();
	my $context = {
		locus      => 'test_locus',
		locus_info => { data_type => 'DNA' }
	};
	my $records = [ { id => '1', sequence => 'ACGT' } ];
	is(
		$plugin->_get_alignment_digest( $context, $records ),
		$plugin->_get_alignment_digest( $context, $records, { operation => 'align' } ),
		'Explicit alignment operation does not change nucleotide digest'
	);
};
subtest 'Reconstruct translated allele records' => sub {
	my $plugin = make_plugin();
	my $groups = [
		{
			id         => 'protein_1',
			sequence   => 'MKA',
			weight     => 2,
			allele_ids => [ '1', '3' ]
		},
		{
			id         => 'protein_2',
			sequence   => 'MKV',
			weight     => 1,
			allele_ids => ['2']
		},
		{
			id         => 'protein_3',
			sequence   => q(),
			weight     => 1,
			allele_ids => ['4']
		}
	];
	is_deeply(
		$plugin->_get_translated_allele_records($groups),
		[
			{ id => '1', sequence => 'MKA' },
			{ id => '3', sequence => 'MKA' },
			{ id => '2', sequence => 'MKV' },
			{ id => '4', sequence => q() }
		],
		'All allele translations reconstructed'
	);
};
subtest 'Variation landscape data' => sub {
	my $plugin = make_plugin();
	$plugin->{'system'}->{'script_name'} = '/cgi-bin/bigsdb.pl';
	my $sites = [
		{
			position       => 1,
			counts         => { A => 3, G => 1 },
			sequence_count => 4,
			valid_count    => 4,
			consensus      => 'A',
			conservation   => 0.75,
			coverage       => 1,
			diversity      => 0.5,
			entropy        => 0.811278
		}
	];
	my $data = $plugin->_get_variation_landscape_data(
		'test_locus',
		$sites,
		{
			data_type => 'DNA',
			job_id    => 'BIGSdb_12345'
		}
	);
	is( $data->{'data_type'},         'DNA', 'Correct data type' );
	is( scalar @{ $data->{'sites'} }, 1,     'One position' );
	is_deeply( $data->{'sites'}->[0]->{'counts'}, { A => 3, G => 1 }, 'Residue counts preserved' );
	is( $data->{'resource'}->{'job_id'},   'BIGSdb_12345', 'Queued resource identifier preserved' );
	is( $data->{'resource'}->{'function'}, 'siteExplorer', 'Correct Site Explorer endpoint' );
	ok( !defined $data->{'resource'}->{'resource_id'}, 'No unrelated local resource identifier' );
};
subtest 'Local variation landscape resource' => sub {
	my $plugin = make_plugin();
	$plugin->{'system'}->{'script_name'} = '/cgi-bin/bigsdb.pl';
	my $data = $plugin->_get_variation_landscape_data(
		'test_locus',
		[],
		{
			data_type   => 'DNA',
			resource_id => 'a' x 64
		}
	);
	is( $data->{'resource'}->{'resource_id'}, 'a' x 64, 'Local resource identifier preserved' );
	ok( !defined $data->{'resource'}->{'job_id'}, 'No queued job identifier' );
};
subtest 'Safe variation JSON embedding' => sub {
	my $plugin = make_plugin();
	my $data   = { label => '</script><script>alert(1)</script>&' };
	my $json   = $plugin->_get_variation_json($data);
	unlike( $json, qr/</x, 'No literal opening angle bracket' );
	unlike( $json, qr/>/x, 'No literal closing angle bracket' );
	unlike( $json, qr/&/x, 'No literal ampersand' );
	is_deeply( JSON::decode_json($json), $data, 'Original JSON data preserved' );
};
subtest 'Variation statistics download rows' => sub {
	my $plugin = make_plugin();
	my $sites  = [
		{
			position       => 1,
			consensus      => 'A',
			sequence_count => 4,
			valid_count    => 4,
			coverage       => 1,
			conservation   => 0.75,
			entropy        => 0.811278,
			diversity      => 0.5
		},
		{
			position        => 2,
			sequence_count  => 4,
			valid_count     => 0,
			coverage        => 0,
			ambiguous_count => 4
		}
	];
	my $rows = $plugin->_get_variation_statistics_rows($sites);
	is( scalar @$rows,          3,    'Header and both alignment positions' );
	is( scalar @{ $rows->[0] }, 14,   'Fourteen statistics columns' );
	is( $rows->[1]->[0],        1,    'First alignment position' );
	is( $rows->[1]->[8],        0.75, 'Conservation preserved' );
	ok( !defined $rows->[2]->[9], 'Undefined entropy preserved' );
};
subtest 'Variation residue count download rows' => sub {
	my $plugin = make_plugin();
	my $sites  = [
		{
			position => 1,
			counts   => { A => 3, G => 1 }
		},
		{
			position => 2,
			counts   => { A => 2, N => 1, '-' => 1 }
		}
	];
	is_deeply(
		$plugin->_get_variation_residue_rows($sites),
		[ [ 'Alignment position', '-', 'A', 'G', 'N' ], [ 1, 0, 3, 1, 0 ], [ 2, 1, 2, 0, 1 ] ],
		'All observed residues represented with zero-filled counts'
	);
};
subtest 'Variation FASTA downloads' => sub {
	my $plugin = make_plugin();
	my $records =
	  [ { id => '1', sequence => 'ACGT' }, { id => '2', sequence => 'GTGT' }, { id => '3', sequence => 'ACGT' } ];
	my $sites = get_site_stats($records);
	my $files = $plugin->_get_variation_fasta_files( 'test', $records, $sites, 'DNA' );
	is( scalar @$files, 3, 'Three nucleotide FASTA downloads' );
	is_deeply( $files->[0]->{'records'}, $records, 'Complete alignment preserved' );
	is( $files->[1]->{'records'}->[0]->{'sequence'}, 'ACGT', 'Majority consensus' );
	is( $files->[2]->{'records'}->[0]->{'sequence'}, 'RYGT', 'IUPAC consensus' );
};
subtest 'Peptide FASTA downloads' => sub {
	my $plugin  = make_plugin();
	my $records = [ { id => '1', sequence => 'MKA' }, { id => '2', sequence => 'MKV' } ];
	my $sites   = get_site_stats( $records, { data_type => 'peptide' } );
	my $files   = $plugin->_get_variation_fasta_files( 'test', $records, $sites, 'peptide' );
	is( scalar @$files,                              2,     'No IUPAC download for peptides' );
	is( $files->[1]->{'records'}->[0]->{'sequence'}, 'MKA', 'Deterministic peptide consensus' );
};
subtest 'Weighted protein landscape data' => sub {
	my $plugin = make_plugin();
	$plugin->{'system'}->{'script_name'} = '/cgi-bin/bigsdb.pl';
	my $records        = [ { sequence => 'MKA', weight => 9 }, { sequence => 'MKV', weight => 1 } ];
	my $unique_records = [ map { +{ %$_, weight => 1 } } @$records ];
	my $sites          = get_site_stats( $records,        { data_type => 'peptide' } );
	my $unique_sites   = get_site_stats( $unique_records, { data_type => 'peptide' } );
	my $data           = $plugin->_get_variation_landscape_data(
		'test_locus',
		$sites,
		{
			data_type    => 'peptide',
			unique_sites => $unique_sites
		}
	);
	is( $data->{'data_type'},                                   'peptide', 'Peptide landscape' );
	is( $data->{'sites'}->[2]->{'sequence_count'},              10,        'Ten allele definitions represented' );
	is( $data->{'unique_sites'}->[2]->{'sequence_count'},       2,         'Two distinct proteins represented' );
	is( $data->{'sites'}->[2]->{'conservation'},                0.9,       'Allele-weighted conservation' );
	is( $data->{'unique_sites'}->[2]->{'conservation'},         0.5,       'Unique-protein-weighted conservation' );
	is( $data->{'summaries'}->{'alleles'}->{'sequence_count'},  10,        'Allele-weighted summary' );
	is( $data->{'summaries'}->{'proteins'}->{'sequence_count'}, 2,         'Unique-protein-weighted summary' );
	ok( !exists $data->{'resource'}, 'No nucleotide Site Explorer resource' );
};
subtest 'Single dataset landscape compatibility' => sub {
	my $plugin = make_plugin();
	$plugin->{'system'}->{'script_name'} = '/cgi-bin/bigsdb.pl';
	my $sites = get_site_stats( [ { sequence => 'ACGT' }, { sequence => 'AGGT' } ] );
	my $data  = $plugin->_get_variation_landscape_data(
		'test_locus',
		$sites,
		{
			data_type => 'DNA',
			job_id    => 'BIGSdb_12345'
		}
	);
	ok( !exists $data->{'unique_sites'}, 'No additional weighting dataset' );
	ok( !exists $data->{'summaries'},    'No weighted summary' );
	is( $data->{'resource'}->{'job_id'}, 'BIGSdb_12345', 'Site Explorer resource preserved' );
};
subtest 'Weighted protein variation downloads' => sub {
	my $plugin = make_plugin();
	my $records =
	  [ { sequence => 'MKA', weight => 10 }, { sequence => 'MKV', weight => 1 }, { sequence => 'MAV', weight => 1 } ];
	my $unique_records = [ map { +{ %$_, weight => 1 } } @$records ];
	my $resources      = {
		site_stats        => get_site_stats( $records,        { data_type => 'peptide' } ),
		unique_site_stats => get_site_stats( $unique_records, { data_type => 'peptide' } )
	};
	my ( @fasta_files, @text_files );
	$plugin->_add_protein_variation_files( 'test', $resources, \@fasta_files, \@text_files );
	is( scalar @fasta_files,                             2,                 'Two consensus downloads' );
	is( scalar @text_files,                              4,                 'Four statistics downloads' );
	is( $fasta_files[0]->{'records'}->[0]->{'sequence'}, 'MKA',             'Allele-weighted consensus' );
	is( $fasta_files[1]->{'records'}->[0]->{'sequence'}, 'MKV',             'Unique-protein-weighted consensus' );
	is( $text_files[0]->{'filename'}, 'test_allele_weighted_positions.txt', 'Allele weighting identified in filename' );
	is(
		$text_files[2]->{'filename'},
		'test_protein_weighted_positions.txt',
		'Protein weighting identified in filename'
	);
};
subtest 'Empty protein variation downloads' => sub {
	my $plugin = make_plugin();
	my ( @fasta_files, @text_files );
	$plugin->_add_protein_variation_files(
		'test',
		{
			site_stats        => [],
			unique_site_stats => []
		},
		\@fasta_files,
		\@text_files
	);
	is_deeply( \@fasta_files, [], 'No empty consensus files' );
	is_deeply( \@text_files,  [], 'No empty statistics files' );
};
done_testing;
