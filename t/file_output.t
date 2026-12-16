#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use File::Temp qw(tempdir);
use BIGSdb::Page;
use BIGSdb::Constants qw(:interface);
my $tmp_dir = tempdir( CLEANUP => 1 );
my $page    = bless { config => { tmp_dir => $tmp_dir } }, 'BIGSdb::Page';
subtest 'Text file output' => sub {
	my $html = $page->get_file_output(
		{
			filename    => 'summary.txt',
			description => 'Summary statistics'
		}
	);
	like( $html, qr/class="file_output"/x,     'Standard file output class' );
	like( $html, qr{href="/tmp/summary.txt"}x, 'Correct download URL' );
	like( $html, qr/Summary[ ]statistics/x,    'Description included' );
	ok( index( $html, TEXT_FILE ) >= 0, 'Standard text icon' );
};
subtest 'Default description' => sub {
	my $html = $page->get_file_output( { filename => 'summary.txt' } );
	like( $html, qr{>summary\.txt</a>}x, 'Filename used as description' );
};
subtest 'File comments' => sub {
	my $html = $page->get_file_output(
		{
			filename    => 'summary.txt',
			description => 'Summary',
			comments    => 'Tab-delimited text'
		}
	);
	like( $html, qr/Tab-delimited[ ]text/x, 'Comments included' );
};
subtest 'File type icons' => sub {
	my %types = (
		txt   => TEXT_FILE,
		tsv   => TEXT_FILE,
		xlsx  => EXCEL_FILE,
		fasta => FASTA_FILE,
		aln   => ALIGN_FILE,
		json  => CODE_FILE,
		zip   => ARCHIVE_FILE,
		other => MISC_FILE
	);
	foreach my $extension ( sort keys %types ) {
		my $html = $page->get_file_output( { filename => "test.$extension" } );
		ok( index( $html, $types{$extension} ) >= 0, "Correct icon for $extension" );
	}
};
subtest 'Image output' => sub {
	my $html = $page->get_file_output(
		{
			filename    => 'chart.png',
			description => 'Example chart'
		}
	);
	like( $html, qr/class="image_file_output"/x,  'Image output class' );
	like( $html, qr/data-lightbox="lightbox-1"/x, 'Lightbox enabled' );
	like( $html, qr{src="/tmp/chart.png"}x,       'Image preview included' );
	ok( index( $html, IMAGE_FILE ) >= 0, 'Standard image icon' );
};
subtest 'File size' => sub {
	open( my $fh, '>', "$tmp_dir/large.txt" ) or die $!;
	print $fh 'A' x ( 2 * 1024 * 1024 );
	close $fh or die $!;
	my $html = $page->get_file_output( { filename => 'large.txt' } );
	like( $html, qr/\(2(?:\.0)?[ ]MB\)/x, 'File size displayed' );
};
subtest 'On-demand file output' => sub {
	my $endpoint_page = bless {}, 'BIGSdb::Page';
	my $html          = $endpoint_page->get_file_output(
		{
			filename    => 'alleles.fasta',
			description => 'Distinct allele sequences',
			url         => '/cgi-bin/bigsdb.pl?function=sequenceDownload&amp;export=alleles',
			on_demand   => 1
		}
	);
	like( $html, qr/class="file_output"/x, 'Standard file output class' );
	like(
		$html,
		qr{href="/cgi-bin/bigsdb\.pl\?function=sequenceDownload&amp;export=alleles"}x,
		'Authorised endpoint URL retained'
	);
	ok( index( $html, FASTA_FILE ) >= 0, 'Standard FASTA icon' );
	unlike( $html, qr/\bMB\)/x, 'No physical file size displayed' );
	unlike( $html, qr{/tmp/}x,  'No temporary file URL' );
};
subtest 'On-demand output ignores coincidentally named temporary files' => sub {
	my $html = $page->get_file_output(
		{
			filename  => 'large.txt',
			url       => '/cgi-bin/bigsdb.pl?function=sequenceDownload',
			on_demand => 1
		}
	);
	unlike( $html, qr/\bMB\)/x, 'Unrelated temporary file size not displayed' );
};
done_testing;
