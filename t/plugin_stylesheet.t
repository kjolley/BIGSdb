#!/usr/bin/env perl
use strict;
use warnings;
use 5.010;
use Test::More;
use BIGSdb::Page;

sub make_page {
	return bless {
		config => {
			relative_css_dir  => '/test/css',
			no_cookie_consent => 1
		},
		system => {}
	  },
	  'BIGSdb::Page';
}
subtest 'Standard page does not load plugin stylesheet' => sub {
	my $page        = make_page();
	my $stylesheets = $page->_get_stylesheets;
	ok( grep( m{/bigsdb\.min\.css\?v=}x, @$stylesheets ), 'Main stylesheet loaded' );
	ok( !grep( m{/Plugins/}x,            @$stylesheets ), 'No plugin stylesheet loaded' );
};
subtest 'Plugin stylesheet loaded after main stylesheet' => sub {
	my $page = make_page();
	$page->{'pluginCSS'} = 'LocusExplorer.min.css';
	my $stylesheets = $page->_get_stylesheets;
	my @paths       = map { s/\?v=.*\z//xr } @$stylesheets;
	is_deeply(
		[ @paths[ -2, -1 ] ],
		[ '/test/css/bigsdb.min.css', '/test/css/Plugins/LocusExplorer.min.css' ],
		'Plugin stylesheet follows main stylesheet'
	);
	like( $stylesheets->[-1], qr/\?v=[0-9]+\z/x, 'Plugin stylesheet has cache version' );
};
subtest 'Administrator stylesheet overrides retained' => sub {
	my $page = make_page();
	$page->{'pluginCSS'} = 'LocusExplorer.min.css';
	$page->{'config'}->{'stylesheets'} = '/custom/override.css';
	my $stylesheets = $page->_get_stylesheets;
	is( $stylesheets->[-1], '/custom/override.css', 'Administrator stylesheet loaded last' );
	like(
		$stylesheets->[-2],
		qr{/Plugins/LocusExplorer\.min\.css\?v=}x,
		'Plugin stylesheet precedes administrator stylesheet'
	);
};
subtest 'Other plugins can declare their own stylesheet' => sub {
	my $page = make_page();
	$page->{'pluginCSS'} = 'ExamplePlugin.min.css';
	my $stylesheets = $page->_get_stylesheets;
	like(
		$stylesheets->[-1],
		qr{\A/test/css/Plugins/ExamplePlugin\.min\.css\?v=}x,
		'Generic plugin stylesheet mechanism'
	);
};
done_testing;
