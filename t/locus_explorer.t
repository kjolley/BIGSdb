#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use File::Temp qw(tempdir);
use Storable   qw(dclone);
use BIGSdb::Utils;
use BIGSdb::Plugins::LocusExplorer;
use BIGSdb::Plugins::Polymorphisms;

{
	package MockLocusDatastore;
	sub get_locus_info {
		my ($self) = @_;
		return { data_type => $self->{'data_type'} };
	}
}

my $tmp_dir = tempdir( CLEANUP => 1 );
my $plugin  = bless {
	datastore => bless( { data_type => 'DNA' }, 'MockLocusDatastore' ),
	config    => { tmp_dir => $tmp_dir }
  },
  'BIGSdb::Plugins::LocusExplorer';

sub get_tsv_rows {
	my ($filename) = @_;
	open( my $fh, '<', "$tmp_dir/$filename" ) or die $!;
	my @lines = <$fh>;
	close $fh;
	chomp @lines;
	splice @lines, 0, 2;
	return [ map { [ split /\t/x, $_, -1 ] } @lines ];
}

subtest 'Invariant alignment' => sub {
	my ( $html, $freqs ) =
	  $plugin->get_snp_schematic( 'test', [qw(ACGT ACGT)], undef, 100 );

	like( $html, qr/0 polymorphic sites found/, 'No polymorphic sites' );
	ok( !defined $freqs, 'No frequency hash' );

	my ($table) = $plugin->get_freq_table( $freqs, { data_type => 'DNA' } );
	ok( !defined $table, 'No frequency table' );
};

subtest 'Biallelic site' => sub {
	my ( $html, $freqs ) =
	  $plugin->get_snp_schematic( 'test', [qw(ACGT AGGT AGGT)], undef, 100 );

	is_deeply( $freqs, { 2 => { C => 1, G => 2 } }, 'Correct counts at polymorphic site' );
	like( $html, qr/1 polymorphic site found/, 'Correct polymorphic site count' );
};

subtest 'Multiallelic site' => sub {
	my ( undef, $freqs ) =
	  $plugin->get_snp_schematic( 'test', [qw(ACGT CCGT GCGT TCGT)], undef, 100 );

	is_deeply( $freqs, { 1 => { A => 1, C => 1, G => 1, T => 1 } }, 'All four nucleotides represented' );
};

subtest 'Case normalisation' => sub {
	my ( undef, $freqs ) =
	  $plugin->get_snp_schematic( 'test', [qw(acgt ACGT aGgt)], undef, 100 );

	is_deeply( $freqs, { 2 => { C => 2, G => 1 } }, 'Case does not create additional polymorphisms' );
};

subtest 'Deterministic ordering' => sub {
	my ($html) =
	  $plugin->get_snp_schematic( 'test', [qw(T G C A)], undef, 100 );

	like( $html, qr{>A</span>.*>C</span>.*>G</span>.*>T</span>}sx, 'Equal counts ordered alphabetically' );
};

subtest 'Ambiguous residues and denominators' => sub {
	my ( undef, $freqs ) =
	  $plugin->get_snp_schematic( 'test', [qw(ACGT NCGT GCGT ATGT)], undef, 100 );

	is_deeply(
		$freqs,
		{
			1 => { A => 2, G => 1, N => 1 },
			2 => { C => 3, T => 1 }
		},
		'Ambiguous residues included in counts'
	);

	my $original = dclone($freqs);
	my ( $html, $filename ) =
	  $plugin->get_freq_table( $freqs, { data_type => 'DNA' } );

	is_deeply( $freqs, $original, 'Frequency hash not modified' );
	like( $html, qr{<th>N</th>}x,  'Additional residue column' );
	like( $html, qr{<th>%N</th>}x, 'Additional percentage column' );

	my $rows = get_tsv_rows($filename);

	is_deeply( $rows->[0], [qw(Position A C G T - N %A %C %G %T %- %N)], 'Correct TSV headers' );

	is_deeply( [ @{ $rows->[1] }[ 0 .. 6 ] ], [ 1, 2, 0, 1, 0, 0, 1 ], 'Correct first-position counts' );

	cmp_ok( $rows->[1]->[7],  '==', 50, 'A percentage at position 1' );
	cmp_ok( $rows->[1]->[9],  '==', 25, 'G percentage at position 1' );
	cmp_ok( $rows->[1]->[12], '==', 25, 'N percentage at position 1' );
	cmp_ok( $rows->[2]->[8],  '==', 75, 'C percentage at position 2' );
	cmp_ok( $rows->[2]->[10], '==', 25, 'T percentage at position 2' );
};

subtest 'Alignment gaps' => sub {
	my ( undef, $freqs ) =
	  $plugin->get_snp_schematic( 'test', [qw(ACGT A-GT A-GT)], undef, 100 );

	is_deeply( $freqs, { 2 => { C => 1, '-' => 2 } }, 'Gaps retained in polymorphic site counts' );

	my ( undef, $filename ) =
	  $plugin->get_freq_table( $freqs, { data_type => 'DNA' } );
	my $rows = get_tsv_rows($filename);

	cmp_ok( $rows->[1]->[10], '==', 66.67, 'Gap percentage' );
};

subtest 'Entirely ambiguous polymorphic position' => sub {
	my ( undef, $freqs ) =
	  $plugin->get_snp_schematic( 'test', [qw(N R Y)], undef, 100 );

	my ( $html, $filename ) =
	  $plugin->get_freq_table( $freqs, { data_type => 'DNA' } );

	ok( defined $html, 'Table generated without division by zero' );
	my $rows = get_tsv_rows($filename);

	is_deeply(
		$rows->[0],
		[qw(Position A C G T - N R Y %A %C %G %T %- %N %R %Y)],
		'All ambiguous residues represented'
	);
};

subtest 'Peptide sequences and stop characters' => sub {
	$plugin->{'datastore'}->{'data_type'} = 'peptide';

	my ( undef, $freqs ) =
	  $plugin->get_snp_schematic( 'test', [qw(MAK MA* MAX)], undef, 100 );

	is_deeply( $freqs, { 3 => { K => 1, '*' => 1, X => 1 } }, 'Stop and ambiguous amino acid retained' );

	my ( $html, $filename ) =
	  $plugin->get_freq_table( $freqs, { data_type => 'peptide' } );

	like( $html, qr{<th>\*</th>}x, 'Stop character column' );
	like( $html, qr{<th>X</th>}x,  'Ambiguous amino acid column' );

	my $rows = get_tsv_rows($filename);
	is_deeply(
		[ @{ $rows->[0] }[ 1 .. 21 ] ],
		[qw(G A L M F W K Q E S P V I C Y H R N D T -)],
		'Original amino acid column order preserved'
	);

	$plugin->{'datastore'}->{'data_type'} = 'DNA';
};

subtest 'Polymorphisms inheritance' => sub {
	my $polymorphisms = bless {
		datastore => $plugin->{'datastore'},
		config    => $plugin->{'config'}
	  },
	  'BIGSdb::Plugins::Polymorphisms';

	my ( undef, $freqs ) =
	  $polymorphisms->get_snp_schematic( 'test', [qw(A A A G)], undef, 100 );

	is_deeply( $freqs, { 1 => { A => 3, G => 1 } }, 'Repeated observations retained by inherited method' );

	my ( undef, $filename ) =
	  $polymorphisms->get_freq_table( $freqs, { data_type => 'DNA' } );

	my $rows = get_tsv_rows($filename);

	cmp_ok( $rows->[1]->[6], '==', 75, 'Repeated observation percentage' );
};

done_testing;
