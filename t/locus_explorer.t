#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use File::Temp qw(tempdir);
use Storable   qw(dclone);
use BIGSdb::Plugins::LocusExplorer;
use BIGSdb::SequenceAnalysis qw(get_site_stats);
my $tmp_dir = tempdir( CLEANUP => 1 );
my $plugin  = bless { config => { tmp_dir => $tmp_dir } },
  'BIGSdb::Plugins::LocusExplorer';

sub get_tsv_rows {
	my ($filename) = @_;
	open( my $fh, '<', "$tmp_dir/$filename" ) or die $!;
	my @lines = <$fh>;
	close $fh;
	chomp @lines;
	return [ map { [ split /\t/x, $_, -1 ] } @lines ];
}

sub get_freqs {
	my ( $sequences, $data_type ) = @_;
	my $records = [ map { +{ sequence => $_ } } @$sequences ];
	my $sites   = get_site_stats( $records, { data_type => $data_type // 'DNA' } );
	return $plugin->_get_polymorphic_site_counts($sites);
}
subtest 'Invariant alignment' => sub {
	my $freqs = get_freqs( [qw(ACGT ACGT)] );
	is_deeply( $freqs, {}, 'No polymorphic sites' );
	my ( $table, $filename ) =
	  $plugin->get_freq_table( $freqs, { data_type => 'DNA' } );
	ok( !defined $table,    'No frequency table' );
	ok( !defined $filename, 'No frequency download' );
};
subtest 'Biallelic site' => sub {
	my $freqs = get_freqs( [qw(ACGT AGGT AGGT)] );
	is_deeply( $freqs, { 2 => { C => 1, G => 2 } }, 'Correct counts at polymorphic site' );
};
subtest 'Multiallelic site' => sub {
	my $freqs = get_freqs( [qw(ACGT CCGT GCGT TCGT)] );
	is_deeply( $freqs, { 1 => { A => 1, C => 1, G => 1, T => 1 } }, 'All four nucleotides represented' );
};
subtest 'Case normalisation' => sub {
	my $freqs = get_freqs( [qw(acgt ACGT aGgt)] );
	is_deeply( $freqs, { 2 => { C => 2, G => 1 } }, 'Case does not create additional polymorphisms' );
};
subtest 'Deterministic frequency table ordering' => sub {
	my $freqs = {
		10 => { A => 1, G => 1 },
		2  => { C => 1, T => 1 },
		1  => { A => 1, C => 1 }
	};
	my ( undef, $filename ) =
	  $plugin->get_freq_table( $freqs, { data_type => 'DNA' } );
	my $rows = get_tsv_rows($filename);
	shift @$rows;
	is_deeply( [ map { $_->[0] } @$rows ], [ 1, 2, 10 ], 'Alignment positions sorted numerically' );
};
subtest 'Ambiguous residues and denominators' => sub {
	my $freqs = get_freqs( [qw(ACGT NCGT GCGT ATGT)] );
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
	is_deeply( $rows->[0],                    [qw(Position A C G T - N %A %C %G %T %- %N)], 'Correct TSV headers' );
	is_deeply( [ @{ $rows->[1] }[ 0 .. 6 ] ], [ 1, 2, 0, 1, 0, 0, 1 ], 'Correct first-position counts' );
	cmp_ok( $rows->[1]->[7],  '==', 50, 'A percentage at position 1' );
	cmp_ok( $rows->[1]->[9],  '==', 25, 'G percentage at position 1' );
	cmp_ok( $rows->[1]->[12], '==', 25, 'N percentage at position 1' );
	cmp_ok( $rows->[2]->[8],  '==', 75, 'C percentage at position 2' );
	cmp_ok( $rows->[2]->[10], '==', 25, 'T percentage at position 2' );
};
subtest 'Alignment gaps' => sub {
	my $freqs = get_freqs( [qw(ACGT A-GT A-GT)] );
	is_deeply( $freqs, { 2 => { C => 1, '-' => 2 } }, 'Gaps retained in polymorphic site counts' );
	my ( undef, $filename ) =
	  $plugin->get_freq_table( $freqs, { data_type => 'DNA' } );
	my $rows = get_tsv_rows($filename);
	cmp_ok( $rows->[1]->[10], '==', 66.67, 'Gap percentage' );
};
subtest 'Entirely ambiguous polymorphic position' => sub {
	my $freqs = get_freqs( [qw(N R Y)] );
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
	my $freqs = get_freqs( [qw(MAK MA* MAX)], 'peptide' );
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
};
subtest 'Weighted sequence occurrences' => sub {
	my $records = [ { sequence => 'A', weight => 3 }, { sequence => 'G', weight => 1 } ];
	my $sites   = get_site_stats( $records, { data_type => 'DNA' } );
	my $freqs   = $plugin->_get_polymorphic_site_counts($sites);
	is_deeply( $freqs, { 1 => { A => 3, G => 1 } }, 'Repeated occurrences retained without duplicating sequences' );
	my ( undef, $filename ) =
	  $plugin->get_freq_table( $freqs, { data_type => 'DNA' } );
	my $rows = get_tsv_rows($filename);
	cmp_ok( $rows->[1]->[6], '==', 75, 'Weighted A percentage' );
	cmp_ok( $rows->[1]->[8], '==', 25, 'Weighted G percentage' );
};
subtest 'Large occurrence counts formatted only in HTML' => sub {
	my $freqs = { 1 => { A => 90_000, G => 10_000 } };
	my ( $html, $filename ) =
	  $plugin->get_freq_table( $freqs, { data_type => 'DNA' } );
	like( $html, qr{<td>90,000</td>}x, 'Large count commified' );
	like( $html, qr{<td>10,000</td>}x, 'Second count commified' );
	my $rows = get_tsv_rows($filename);
	is( $rows->[1]->[1], 90_000, 'Raw numerical count in TSV' );
	is( $rows->[1]->[3], 10_000, 'Second raw numerical count in TSV' );
	cmp_ok( $rows->[1]->[6], '==', 90, 'Correct weighted percentage' );
};
done_testing;
