#LocusExplorer.pm - Plugin for BIGSdb
#Written by Keith Jolley
#Copyright (c) 2010-2026, University of Oxford
#E-mail: keith.jolley@biology.ox.ac.uk
#
#This file is part of Bacterial Isolate Genome Sequence Database (BIGSdb).
#
#BIGSdb is free software: you can redistribute it and/or modify
#it under the terms of the GNU General Public License as published by
#the Free Software Foundation, either version 3 of the License, or
#(at your option) any later version.
#
#BIGSdb is distributed in the hope that it will be useful,
#but WITHOUT ANY WARRANTY; without even the implied warranty of
#MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
#GNU General Public License for more details.
#
#You should have received a copy of the GNU General Public License
#along with BIGSdb.  If not, see <http://www.gnu.org/licenses/>.
package BIGSdb::Plugins::LocusExplorer;
use strict;
use warnings;
use 5.010;
use parent                   qw(BIGSdb::Plugin);
use BIGSdb::SequenceAnalysis qw(
  get_site_stats
  get_sequence_stats
  get_length_histogram
  get_alignment_summary
  get_consensus_from_sites
);
use BIGSdb::Utils;
use BIGSdb::Constants qw(TEXT_FILE);
use Digest::SHA       qw(sha256_hex);
use JSON              qw(encode_json decode_json);
use Time::Local       qw(timegm);
use Log::Log4perl     qw(get_logger);
use Fcntl             qw(O_WRONLY O_CREAT O_EXCL);
my $logger = get_logger('BIGSdb.Plugins');
use Bio::SeqIO;
use constant MAX_SEQUENCES              => 5000;
use constant MAX_DISPLAY_PROTEIN_GROUPS => 100;
use constant MAX_DISPLAY_ALIGNMENT_ROWS => 20;
use constant DEFAULT_INSPECTION_LIMIT   => 50;
use constant MAX_INSPECTION_LIMIT       => 200;
use constant DEFAULT_SEQUENCE_ROWS      => 25;
use constant MAX_SEQUENCE_ROWS          => 100;
use constant DEFAULT_SEQUENCE_WIDTH     => 50;
use constant MAX_SEQUENCE_WIDTH         => 200;
use constant STYLESHEET                 => 'https://pubmlst.org/css/bigsdb.min.css';

sub get_attributes {
	my ($self) = @_;
	my %att = (
		name    => 'Locus Explorer',
		authors => [
			{
				name        => 'Keith Jolley',
				affiliation => 'University of Oxford, UK',
				email       => 'keith.jolley@biology.ox.ac.uk',
			}
		],
		description      => 'Tool for analysing allele sequences stored for particular locus',
		full_description => 'This plugin generates a schematic showing the polymorphic sites within a locus, '
		  . 'calculate the GC content, codon usage, and generate aligned translated sequences for selected alleles.',
		category   => 'Analysis',
		menutext   => 'Locus Explorer',
		module     => 'LocusExplorer',
		url        => "$self->{'config'}->{'doclink'}/data_analysis/locus_explorer.html",
		version    => '2.0.0',
		dbtype     => 'sequences',
		seqdb_type => 'sequences',
		input      => 'query',
		section    => 'postquery,analysis',
		requires   => 'aligner,offline_jobs',
		image      => '/images/plugins/LocusExplorer/screenshot.png',
		order      => 50
	);
	return \%att;
}

sub get_initiation_values {
	my ($self) = @_;
	my $function = $self->{'cgi'}->param('function') // q();
	if (   $function eq 'analysisStatus'
		|| $self->_is_inspection_function($function) )
	{
		return {
			type    => 'json',
			noCache => 1
		};
	}
	if ( $function eq 'analysisResults' ) {
		return {
			type    => 'no_header',
			noCache => 1
		};
	}
	return {
		'jQuery.tablesort' => 1,
		select2            => 1,
		billboard          => 1,
		pluginJS           => 'LocusExplorer.min.js',
		noCache            => 1
	};
}

sub get_plugin_javascript {
	my ($self) = @_;
	my $buffer = <<'END';
$(function () {
	var $form = $('#locus_explorer_form');

	if ($form.length) {
		$('#locus').select2({
			width: 'resolve',
			dropdownAutoWidth: true
		});

		function update_selection() {
			var custom = $('#selection').val() === 'custom';
			$('#custom_allele_selection').toggle(custom);
		}

		$('#selection').on('change', update_selection);
		update_selection();

		$('#locus').on('change', function () {
			$('#selection').val('all');
			$('#allele_paste_list').val('');
			$('#query_file,#list_file,#selection_locus').val('');
			$('#locus_explorer_apply').trigger('click');
		});
	}
	BIGSdbLocusExplorer.initialise();
	var $wait = $('#locus_alignment_wait');

	if (!$wait.length) {
		return;
	}

	var $status = $('#locus_alignment_status');
	var $spinner = $('#locus_alignment_spinner');
	var $retry = $('#locus_alignment_retry');
	var $results = $('#locus_alignment_results');

	var jobId = $wait.attr('data-job-id');
	var instance = $wait.attr('data-instance');
	var started = Date.now();
	var interval = 1000;
	var failures = 0;
	var stopped = false;
	var timer;
	var request;

	var elapsedTimer = setInterval(function () {
		$('#locus_alignment_elapsed').text(
			Math.floor((Date.now() - started) / 1000)
		);
	}, 1000);

	function get_parameters(action) {
		return {
			db: instance,
			page: 'plugin',
			name: 'LocusExplorer',
			function: action,
			job_id: jobId
		};
	}

	function stop_polling() {
		stopped = true;
		clearTimeout(timer);
		clearInterval(elapsedTimer);
		$spinner.hide();
	}

	function show_error(message, retryable) {
		stop_polling();
		$status.text(message).addClass('statusbad');
		$retry.toggle(retryable);
	}

	function schedule_poll() {
		if (!stopped) {
			timer = setTimeout(poll, interval);
			interval = Math.min(interval + 500, 5000);
		}
	}
	
	function connection_failure() {
		if (stopped) {
			return;
		}
	
		failures++;
	
		if (failures >= 5) {
			show_error(
				'The connection to the analysis service was interrupted.',
				true
			);
			return;
		}
	
		$status.text('Connection interrupted. Retrying...');
		schedule_poll();
	}

	function load_results() {
		$status.text('Loading analysis results...');

		request = $.ajax({
			url: window.location.pathname,
			method: 'GET',
			data: get_parameters('analysisResults'),
			dataType: 'html',
			cache: false,
			timeout: 60000
		}).done(function (html) {
			stop_polling();
			$results.replaceWith(html);
			$('table.tablesorter').tablesorter();
			BIGSdbLocusExplorer.initialise();
		}).fail(function () {
			show_error('Unable to retrieve the analysis results.', true);
		});
	}

	function poll() {
		if (stopped) {
			return;
		}

		request = $.ajax({
			url: window.location.pathname,
			method: 'GET',
			data: get_parameters('analysisStatus'),
			dataType: 'json',
			cache: false,
			timeout: 15000
		}).done(function (data) {
			failures = 0;

			switch (data.status) {
			case 'queued':
				var message = 'Waiting for an available processing slot.';

				if (Number(data.jobs_ahead) > 0) {
					message += ' Approximately ' +
						data.jobs_ahead + ' job(s) ahead.';
				}

				$status.text(message);
				schedule_poll();
				break;

			case 'running':
				$status.text(data.stage || 'Processing sequences...');
				schedule_poll();
				break;

			case 'finished':
				load_results();
				break;

			default:
				show_error(
					data.message || 'The alignment task is unavailable.',
					false
				);
			}
		}).fail(connection_failure);
	}

	$retry.on('click', function () {
		stopped = false;
		failures = 0;
		interval = 1000;

		$retry.hide();
		$spinner.show();
		$status.removeClass('statusbad').text('Reconnecting...');

		elapsedTimer = setInterval(function () {
			$('#locus_alignment_elapsed').text(
				Math.floor((Date.now() - started) / 1000)
			);
		}, 1000);

		poll();
	});

	$(window).on('pagehide', function () {
		stop_polling();

		if (request) {
			request.abort();
		}
	});

	schedule_poll();
});
END
	return $buffer;
}

sub _get_overview_records {
	my ( $self, $context ) = @_;
	my $locus      = $context->{'locus'};
	my $allele_ids = $context->{'selection'}->{'allele_ids'};
	return [] if !@$allele_ids;
	my $query = 'SELECT allele_id AS id,sequence,date_entered FROM sequences WHERE locus=? ';
	if ( $context->{'selection'}->{'mode'} eq 'all' ) {
		$query .= q(AND allele_id NOT IN ('0','N','P'));
	} else {
		my $temp_table = $self->{'datastore'}->create_temp_list_table_from_array( 'text', $allele_ids );
		$query .= qq(AND allele_id IN (SELECT value FROM $temp_table));
	}
	my $order =
	  $context->{'locus_info'}->{'allele_id_format'} eq 'integer'
	  ? 'CAST (allele_id AS integer)'
	  : 'allele_id';
	$query .= " ORDER BY $order";
	return $self->{'datastore'}->run_query( $query, $locus, { fetch => 'all_arrayref', slice => {} } );
}

sub get_html_header {
	my ($self) = @_;
	my $stylesheet = $self->{'config'}->{'stylesheet'} // STYLESHEET;
	my $buffer =
		qq(<!DOCTYPE html>\n)
	  . qq(<html><head><title>Polymorphic site analysis</title>\n)
	  . qq(<meta name="viewport" content="width=device-width" />\n)
	  . qq(<link rel="stylesheet" type="text/css" href="$stylesheet" media="Screen" />\n)
	  . qq(<meta http-equiv="Content-Type" content="text/html; charset=utf-8" />\n</head><body>\n);
	return $buffer;
}

sub run {
	my ($self)   = @_;
	my $q        = $self->{'cgi'};
	my $function = $q->param('function') // q();
	if ( $function eq 'analysisStatus' ) {
		$self->_analysis_status;
		return;
	}
	if ( $function eq 'analysisResults' ) {
		$self->_analysis_results;
		return;
	}
	if ( $self->_is_inspection_function($function) ) {
		$self->_sequence_inspection($function);
		return;
	}
	my $set_id = $self->get_set_id;
	my ( $display_loci, $cleaned ) =
	  $self->{'datastore'}->get_locus_list( { set_id => $set_id, no_list_by_common_name => 1 } );
	say q(<h1>Locus Explorer</h1>);
	if ( !@$display_loci ) {
		$self->print_bad_status( { message => q(No loci have been defined for this database.) } );
		return;
	}
	my $locus = $self->_get_selected_locus($display_loci);
	if ( !defined $locus ) {
		$self->print_bad_status( { message => q(Invalid locus selected.), navbar => 1 } );
		return;
	}
	if ( ( $q->param('function') // q() ) eq 'siteExplorer' ) {
		$self->_site_explorer($locus);
		return;
	}
	my $locus_info = $self->{'datastore'}->get_locus_info($locus);
	return if !$locus_info;
	my $available = $self->_get_available_alleles( $locus, $locus_info );
	my $selection = $self->_resolve_allele_selection( $locus, $available );
	my $analyses  = $self->_get_available_analyses( $locus, $locus_info, $selection->{'allele_ids'} );
	my $analysis  = $q->param('analysis') // 'overview';
	if ( $q->param('apply_selection') ) {
		$analysis = 'overview';
	}
	if ( !grep { $_ eq $analysis } @$analyses ) {
		$analysis = 'overview';
	}
	my $context = {
		locus        => $locus,
		locus_info   => $locus_info,
		display_loci => $display_loci,
		cleaned      => $cleaned,
		available    => $available,
		selection    => $selection,
		analyses     => $analyses,
		analysis     => $analysis
	};
	$self->_print_interface($context);
	if ( $selection->{'error'} ) {
		$self->print_bad_status( { message => $selection->{'error'} } );
		return;
	}
	if ( !@{ $selection->{'allele_ids'} } ) {
		$self->print_bad_status( { message => q(No sequences selected or available for analysis.) } );
		return;
	}
	$self->_dispatch_analysis($context);
	return;
}

sub _get_selected_locus {
	my ( $self, $display_loci ) = @_;
	my $q         = $self->{'cgi'};
	my $requested = $q->param('locus') // $display_loci->[0];
	foreach my $display_locus (@$display_loci) {
		my $locus = $display_locus;
		$locus =~ s/^cn_//x;
		my $requested_locus = $requested;
		$requested_locus =~ s/^cn_//x;
		next if $locus ne $requested_locus;
		$q->param( locus => $display_locus );
		return $locus;
	}
	return;
}

sub _get_available_alleles {
	my ( $self, $locus, $locus_info ) = @_;
	my $order =
	  $locus_info->{'allele_id_format'} eq 'integer'
	  ? 'CAST (allele_id AS integer)'
	  : 'allele_id';
	return $self->{'datastore'}->run_query(
		'SELECT allele_id FROM sequences WHERE locus=? ' . "AND allele_id NOT IN ('0', 'N', 'P') ORDER BY $order",
		$locus, { fetch => 'col_arrayref' } );
}

sub _get_selection_mode {
	my ($self)    = @_;
	my $q         = $self->{'cgi'};
	my $selection = $q->param('selection');
	if ( defined $selection ) {
		return $selection if grep { $_ eq $selection } qw(all query custom);
		return 'invalid';
	}
	my @legacy_ids = $q->multi_param('allele_ids');
	return 'custom' if @legacy_ids;
	return 'query'  if $q->param('query_file');
	return 'all';
}

sub _resolve_allele_selection {
	my ( $self, $locus, $available ) = @_;
	my $q              = $self->{'cgi'};
	my $mode           = $self->_get_selection_mode;
	my $previous_locus = $q->param('selection_locus');
	my $paste_list     = $q->param('allele_paste_list') // q();
	my $query_file     = $q->param('query_file');
	my $list_file      = $q->param('list_file');
	if (   defined $previous_locus
		&& length $previous_locus
		&& $previous_locus ne $locus )
	{
		$mode       = 'all';
		$paste_list = q();
		$q->delete($_) foreach qw(query_file list_file allele_ids);
		$query_file = undef;
		$list_file  = undef;
	}
	my $selection = {
		mode       => $mode,
		paste_list => $paste_list,
		query_file => $query_file,
		list_file  => $list_file,
		allele_ids => []
	};
	if ( $mode eq 'all' ) {
		$selection->{'allele_ids'} = $available;
		return $selection;
	}
	if ( $mode eq 'invalid' ) {
		$selection->{'error'} = q(Invalid allele selection mode.);
		return $selection;
	}
	my @requested;
	if ( $mode eq 'query' ) {
		if ( !$query_file ) {
			$selection->{'error'} = q(No originating allele query is available.);
			return $selection;
		}
		my $query_ids = $self->get_allele_id_list( $query_file, $list_file );
		if ( ref $query_ids ne 'ARRAY' ) {
			$selection->{'error'} = q(The originating allele query could not be retrieved.);
			return $selection;
		}
		@requested = @$query_ids;
	} else {
		@requested = split /\s+/x, $paste_list;
		if ( !length $paste_list ) {
			@requested = $q->multi_param('allele_ids');
		}
		$selection->{'paste_list'} = join "\n", @requested;
	}
	my %valid = map { $_ => 1 } @$available;
	my %seen;
	my ( @selected, @invalid );
	foreach my $allele_id (@requested) {
		next if !length $allele_id;
		next if $seen{$allele_id}++;
		if ( $valid{$allele_id} ) {
			push @selected, $allele_id;
		} else {
			push @invalid, $allele_id;
		}
	}
	if (@invalid) {
		my $count_invalid = @invalid;
		$selection->{'error'} =
		  $count_invalid == 1
		  ? q(1 selected allele identifier is not valid for this locus. )
		  : qq($count_invalid selected allele identifiers are not valid for this locus. );
		$selection->{'error'} .= q(Please check the selection.);
		return $selection;
	}
	$selection->{'allele_ids'} = \@selected;
	return $selection;
}

sub _get_available_analyses {
	my ( $self, $locus, $locus_info, $allele_ids ) = @_;
	my @analyses = ('overview');
	return \@analyses if !@$allele_ids;
	my $length_varies     = $self->_does_seq_length_vary( $locus, $allele_ids );
	my $aligner_available = $self->{'config'}->{'muscle_path'}
	  || $self->{'config'}->{'mafft_path'};
	my $can_align = !$length_varies || $aligner_available;
	push @analyses, 'snp' if $can_align;
	if ( $locus_info->{'data_type'} eq 'DNA' ) {
		push @analyses, 'codon'
		  if $self->{'config'}->{'emboss_path'};
		push @analyses, 'translate'
		  if $locus_info->{'coding_sequence'}
		  && $self->{'config'}->{'jobs_db'};
	}
	return \@analyses;
}

sub run_job {
	my ( $self, $job_id, $params ) = @_;
	my $locus = $params->{'locus'};
	$self->{'jobManager'}->update_job_status( $job_id, { percent_complete => -1 } );    #indeterminate length of time
	$params->{'analysis'} //= 'snp';
	my @allele_ids = split /\|\|/x, $params->{'allele_ids'};
	my $locus_info = $self->{'datastore'}->get_locus_info($locus);
	if ( $params->{'analysis'} eq 'snp' ) {
		my ( $seqs, undef, $prefix ) = $self->_get_seqs( $params->{'locus'}, \@allele_ids );
		if ( !@$seqs ) {
			$self->{'jobManager'}
			  ->update_job_status( $job_id, { message_html => '<p>No sequences retrieved for analysis.</p>' } );
			return;
		}
		my $temp      = BIGSdb::Utils::get_random();
		my $html_file = "$self->{'config'}->{tmp_dir}/$temp.html";
		my ( $buffer, $freqs ) = $self->get_snp_schematic( $locus, $seqs, undef, $params->{'alignwidth'} );
		open( my $html_fh, '>', $html_file ) || $logger->error("Can't open $html_file for writing");
		print $html_fh $self->get_html_header($locus);
		say $html_fh q(<h1>Polymorphic site analysis</h1><div class="box" id="resultspanel">);
		print $html_fh $buffer;
		say $html_fh q(</div>);
		( $buffer, undef ) = $self->get_freq_table( $freqs, $locus_info );
		print $html_fh $buffer;
		say $html_fh q(</body></html>);
		$self->{'jobManager'}
		  ->update_job_output( $job_id, { filename => "$temp.html", description => 'Locus schematic (HTML format)' } );
		$self->delete_temp_files("$prefix*");
	} elsif ( $params->{'analysis'} eq 'translate' ) {
		my $orf        = $locus_info->{'orf'} // 1;
		my $final_file = $self->_run_translate( $locus, \@allele_ids, { alignwidth => $params->{'alignwidth'} } );
		if ( -e $final_file ) {
			( my $rel_file_path = $final_file ) =~ s/.*\///x;
			$self->{'jobManager'}->update_job_output( $job_id,
				{ filename => $rel_file_path, description => 'Aligned translated sequence' } );
		}
	}
	return;
}

sub _print_analysis_navigation {
	my ( $self, $context ) = @_;
	my $labels = {
		overview  => 'Overview',
		snp       => 'Variation',
		codon     => 'Codon usage',
		translate => 'Translation'
	};
	say q(<nav aria-label="Locus Explorer analyses">);
	say q(<div class="locus_explorer_navigation">);
	foreach my $analysis ( @{ $context->{'analyses'} } ) {
		my $current = $analysis eq $context->{'analysis'};
		my $class =
		  $current
		  ? 'button locus_explorer_active'
		  : 'button';
		my $aria = $current ? ' aria-current="page"' : q();
		say qq(<button type="submit" name="analysis" value="$analysis" )
		  . qq(class="$class"$aria>$labels->{$analysis}</button> );
	}
	say q(</div></nav>);
	return;
}

sub _dispatch_analysis {
	my ( $self, $context ) = @_;
	my $analysis   = $context->{'analysis'};
	my $locus      = $context->{'locus'};
	my $allele_ids = $context->{'selection'}->{'allele_ids'};
	if ( $analysis eq 'overview' ) {
		$self->_overview($context);
		return;
	}
	if ( $analysis eq 'snp' ) {
		$self->_snp($context);
		return;
	}
	if ( $analysis eq 'codon' ) {
		$self->_codon( $locus, $allele_ids );
		return;
	}
	if ( $analysis eq 'translate' ) {
		$self->_translate($context);
	}
	return;
}

sub _overview {
	my ( $self, $context ) = @_;
	my $records = $self->_get_overview_records($context);
	if ( !@$records ) {
		$self->print_bad_status( { message => q(No sequences retrieved for analysis.) } );
		return;
	}
	my $stats = get_sequence_stats(
		$records,
		{
			data_type              => $context->{'locus_info'}->{'data_type'},
			include_sequence_stats => 1
		}
	);
	my $charts  = $self->_get_overview_chart_data( $context, $records, $stats );
	my $cleaned = $self->clean_locus( $context->{'locus'} );
	say q(<div class="box" id="resultspanel">);
	say qq(<h2>$cleaned &ndash; Overview</h2>);
	$self->_print_overview_summary( $context, $stats );
	$self->_print_overview_locus_link($context);
	say q(</div>);
	$self->_print_overview_charts($charts);
	$self->_print_overview_downloads( $context, $records, $stats, $charts );
	return;
}

sub _format_overview_value {
	my ( $self, $value, $options ) = @_;
	$options //= {};
	return 'N/A' if !defined $value;
	if ( $options->{'percentage'} ) {
		$value *= 100;
	}
	my $formatted =
	  defined $options->{'decimal_places'}
	  ? BIGSdb::Utils::decimal_place( $value, $options->{'decimal_places'} )
	  : $value;
	$formatted .= '%' if $options->{'percentage'};
	return $formatted;
}

sub _get_overview_summary {
	my ( $self, $context, $stats ) = @_;
	my $dna     = $context->{'locus_info'}->{'data_type'} eq 'DNA';
	my $unit    = $dna ? 'bp' : 'aa';
	my @summary = ( [ 'Selected alleles', $stats->{'record_count'} ], [ 'Sequence type', $dna ? 'DNA' : 'Peptide' ] );
	if ($dna) {
		push @summary, [ 'Coding sequence', $context->{'locus_info'}->{'coding_sequence'} ? 'Yes' : 'No' ];
	}
	if ( $stats->{'min_length'} == $stats->{'max_length'} ) {
		push @summary, [ 'Sequence length', "$stats->{'min_length'} $unit" ];
	} else {
		push @summary,
		  [ 'Minimum length', "$stats->{'min_length'} $unit" ], [ 'Maximum length', "$stats->{'max_length'} $unit" ],
		  [
			'Mean length', $self->_format_overview_value( $stats->{'mean_length'}, { decimal_places => 2 } ) . " $unit"
		  ],
		  [ 'Median length', "$stats->{'median_length'} $unit" ];
	}
	if ($dna) {
		my @gc_fields = (
			[ 'Mean allele GC content',   'mean_gc_proportion' ],
			[ 'Median allele GC content', 'median_gc_proportion' ],
			[ 'Minimum GC content',       'min_gc_proportion' ],
			[ 'Maximum GC content',       'max_gc_proportion' ],
			[ 'Aggregate GC content',     'gc_proportion' ]
		);
		foreach my $field (@gc_fields) {
			push @summary,
			  [
				$field->[0],
				$self->_format_overview_value(
					$stats->{ $field->[1] },
					{
						percentage     => 1,
						decimal_places => 2
					}
				)
			  ];
		}
		push @summary, [ 'Alleles with calculable GC content', $stats->{'gc_sequence_count'} ];
	}
	push @summary, [ 'Ambiguous residues', $stats->{'ambiguous_count'} ];
	if ( !$dna ) {
		push @summary, [ 'Stop characters', $stats->{'stop_count'} ];
	}
	return \@summary;
}

sub _print_overview_locus_link {
	my ( $self, $context ) = @_;
	my $locus = $context->{'locus'};
	my $desc_exists =
	  $self->{'datastore'}->run_query( 'SELECT EXISTS(SELECT * FROM locus_descriptions WHERE locus=?)', $locus );
	return if !$desc_exists;
	say qq(<p><a href="$self->{'system'}->{'script_name'}?db=$self->{'instance'}&amp;)
	  . qq(page=locusInfo&amp;locus=$locus">Further information about this locus</a></p>);
	return;
}

sub _print_overview_summary {
	my ( $self, $context, $stats ) = @_;
	my $summary = $self->_get_overview_summary( $context, $stats );
	say q(<div class="locus_explorer_metrics">);
	foreach my $metric (@$summary) {
		my ( $label, $value ) = @$metric;
		say q(<div class="locus_explorer_metric">);
		say qq(<div class="locus_explorer_metric_label">$label</div>);
		say qq(<div class="locus_explorer_metric_value">$value</div>);
		say q(</div>);
	}
	say q(</div>);
	return;
}

sub _get_overview_chart_data {
	my ( $self, $context, $records, $stats ) = @_;
	my @charts;
	if ( $stats->{'min_length'} != $stats->{'max_length'} ) {
		my $unit =
		  $context->{'locus_info'}->{'data_type'} eq 'DNA'
		  ? 'bp'
		  : 'aa';
		push @charts,
		  {
			id      => 'locus_length_chart',
			title   => 'Sequence length distribution',
			x_label => "Sequence length ($unit)",
			y_label => 'Alleles',
			type    => 'bar',
			data    => get_length_histogram( $stats->{'length_counts'} )
		  };
	}
	if ( $stats->{'gc_sequence_count'} ) {
		push @charts,
		  {
			id      => 'locus_gc_chart',
			title   => 'GC content distribution',
			x_label => 'GC content (%)',
			y_label => 'Alleles',
			type    => 'bar',
			data    => $self->_get_gc_histogram($stats)
		  };
	}
	if ( $stats->{'valid_count'} ) {
		push @charts,
		  {
			id      => 'locus_composition_chart',
			title   => 'Residue composition',
			x_label => 'Residue',
			y_label => 'Proportion (%)',
			type    => 'bar',
			data    => $self->_get_composition_data( $context, $stats )
		  };
	}
	my $growth = $self->_get_registration_data($records);
	if (@$growth) {
		push @charts,
		  {
			id        => 'locus_registration_chart',
			title     => 'Registration dates of selected alleles',
			'x_label' => 'Registration period',
			'y_label' => 'Cumulative allele count',
			type      => 'line',
			data      => $growth
		  };
	}
	return \@charts;
}

sub _print_immediate_variation {
	my ( $self, $context, $records ) = @_;
	my $resource_id = $self->_store_local_alignment_resource( $context, $records );
	if ( !$resource_id ) {
		$self->print_bad_status( { message => q(Cannot prepare sequence data.) } );
		return;
	}
	$self->_print_variation_results(
		$context->{'locus'},
		$records,
		{
			resource_id => $resource_id
		}
	);
	return;
}

sub _start_alignment {
	my ( $self, $context, $records, $options ) = @_;
	$options //= {};
	my $q     = $self->{'cgi'};
	my $owner = $self->get_analysis_owner;
	if ( !$owner ) {
		$self->print_bad_status( { message => q(A browser session is required for this analysis.) } );
		return;
	}
	my $digest = $self->_get_alignment_digest( $context, $records, $options );
	my $params = {
		locus        => $context->{'locus'},
		data_type    => $context->{'locus_info'}->{'data_type'},
		input_digest => $digest,
		owner_type   => $owner->{'type'}
	};
	$params->{'owner_digest'} = $owner->{'digest'}
	  if $owner->{'type'} eq 'session';
	if ( ( $options->{'operation'} // 'align' ) eq 'translate' ) {
		$params->{'operation'}         = 'translate';
		$params->{'orf'}               = $options->{'orf'}               // 1;
		$params->{'translation_table'} = $options->{'translation_table'} // 11;
	}
	my $set_id = $self->get_set_id;
	$params->{'set_id'} = $set_id if defined $set_id;
	my $submission = {
		dbase_config => $self->{'instance'},
		ip_address   => $q->remote_host,
		module       => 'SequenceAlignment',
		username     => $self->{'username'},
		no_progress  => 1,
		parameters   => $params
	};
	my $count = scalar @$records;
	return if $self->_reuse_alignment( $submission, $count );
	$submission->{'data'} = { input => $records };
	my $job_id = $self->{'jobManager'}->add_job($submission);

	if ( !defined $job_id ) {
		$self->print_bad_status( { message => q(The alignment could not be submitted. Please try again later.) } );
		return;
	}
	my $job = $self->{'jobManager'}->get_job($job_id);
	if ( !$job ) {
		$self->print_bad_status( { message => q(The alignment task is unavailable.) } );
		return;
	}
	if ( $job->{'status'} =~ /\Arejected\s+-\s+duplicate\s+job\s+\(([^)]+)\)\z/x ) {
		return if $self->_reuse_alignment( $submission, $count );
	}
	$self->_print_alignment_wait( $job_id, $count );
	return;
}

sub _get_authorised_alignment_job {
	my ( $self, $job_id ) = @_;
	return if !defined $job_id;
	return if $job_id !~ /\ABIGSdb_[0-9_]+\z/x;
	my $manager = $self->{'jobManager'};
	my $job     = $manager->get_job($job_id);
	return if !$job;
	return if $job->{'module'} ne 'SequenceAlignment';
	return if $job->{'dbase_config'} ne $self->{'instance'};
	my $username = $self->{'username'} // q();
	return if ( $job->{'username'} // q() ) ne $username;
	my $params = $manager->get_job_params($job_id);
	return if ref $params ne 'HASH';
	return
	  if !$self->analysis_owner_matches(
		{
			type     => $params->{'owner_type'},
			username => $job->{'username'},
			digest   => $params->{'owner_digest'}
		}
	  );
	my $set_id = $self->get_set_id;
	return if ( $params->{'set_id'} // q() ) ne ( $set_id // q() );
	my ( $display_loci, undef ) = $self->{'datastore'}->get_locus_list(
		{
			set_id                 => $set_id,
			no_list_by_common_name => 1
		}
	);
	my $locus = $params->{'locus'};
	return if !defined $locus;
	my $allowed = 0;

	foreach my $display_locus (@$display_loci) {
		my $actual_locus = $display_locus;
		$actual_locus =~ s/^cn_//x;
		if ( $actual_locus eq $locus ) {
			$allowed = 1;
			last;
		}
	}
	return if !$allowed;
	return {
		job    => $job,
		params => $params
	};
}

sub _analysis_status {
	my ($self) = @_;
	my $job_id = $self->{'cgi'}->param('job_id');
	my $task   = $self->_get_authorised_alignment_job($job_id);
	say encode_json( $self->_get_alignment_status( $job_id, $task ) );
	return;
}

sub _get_alignment_status {
	my ( $self, $job_id, $task ) = @_;
	return {
		status  => 'unavailable',
		message => 'The alignment task is unavailable or has expired.'
	} if !$task;
	my $job    = $task->{'job'};
	my $status = $job->{'status'};
	return {
		status     => 'queued',
		jobs_ahead => scalar $self->{'jobManager'}->get_jobs_ahead_in_queue($job_id)
	  }
	  if $status eq 'submitted';
	return {
		status => 'running',
		stage  => $job->{'stage'} // 'Preparing alignment'
	} if $status eq 'started';
	return { status => 'finished' } if $status eq 'finished';
	return {
		status  => 'cancelled',
		message => 'The alignment task was cancelled.'
	} if $status eq 'cancelled';
	return {
		status  => 'rejected',
		message => 'The alignment request was rejected. A job limit may have been reached.'
	  }
	  if $status =~ /\Arejected/x;
	return {
		status  => 'failed',
		message => 'Sequence alignment failed.'
	};
}

sub _analysis_results {
	my ($self) = @_;
	my $job_id = $self->{'cgi'}->param('job_id');
	my $task   = $self->_get_authorised_alignment_job($job_id);
	if ( !$task || $task->{'job'}->{'status'} ne 'finished' ) {
		$self->print_bad_status( { message => q(Alignment results are not available.) } );
		return;
	}
	if ( !$self->_print_completed_alignment( $job_id, $task ) ) {
		$self->print_bad_status( { message => q(The alignment results are incomplete or have expired.) } );
	}
	return;
}

sub _print_completed_alignment {
	my ( $self, $job_id, $task ) = @_;
	my $operation = $task->{'params'}->{'operation'} // 'align';
	return $self->_print_completed_translation( $job_id, $task )
	  if $operation eq 'translate';
	return if $operation ne 'align';
	my $manager = $self->{'jobManager'};
	my $records = $manager->get_job_data( $job_id, 'alignment' );
	my $sites   = $manager->get_job_data( $job_id, 'site_stats' );
	return
		 if ref $records ne 'ARRAY'
	  || !@$records
	  || ref $sites ne 'ARRAY'
	  || !@$sites;
	$self->_print_variation_results(
		$task->{'params'}->{'locus'},
		$records,
		{
			job_id => $job_id,
			sites  => $sites
		}
	);
	return 1;
}

sub _reuse_alignment {
	my ( $self, $submission, $count ) = @_;
	my $manager = $self->{'jobManager'};
	my $job_ids = $manager->find_reusable_jobs($submission);
	foreach my $job_id ( @{ $job_ids // [] } ) {
		my $task = $self->_get_authorised_alignment_job($job_id);
		next if !$task;
		next
		  if ( $task->{'params'}->{'input_digest'} // q() ) ne $submission->{'parameters'}->{'input_digest'};
		my $status = $task->{'job'}->{'status'};
		if ( $status eq 'finished' ) {
			next     if !$manager->job_data_exists( $job_id, 'alignment' );
			next     if !$manager->job_data_exists( $job_id, 'site_stats' );
			return 1 if $self->_print_completed_alignment( $job_id, $task );
			next;
		}
		if ( $status eq 'started' || $status eq 'submitted' ) {
			$self->_print_alignment_wait( $job_id, $count );
			return 1;
		}
	}
	return;
}

sub _print_alignment_wait {
	my ( $self, $job_id, $count ) = @_;
	say q(<div class="box" id="locus_alignment_results">);
	say qq(<div id="locus_alignment_wait" data-job-id="$job_id" ) . qq(data-instance="$self->{'instance'}">);
	say q(<div style="display:flex;align-items:center;gap:1.5em;padding:1em">);
	say q(<span class="wait_icon fas fa-sync-alt fa-spin fa-3x" )
	  . q(id="locus_alignment_spinner" aria-hidden="true"></span>);
	say q(<div>);
	say q(<p id="locus_alignment_status" role="status" aria-live="polite">)
	  . q(Waiting for an available processing slot.</p>);
	say qq(<p>$count allele sequences selected.</p>);
	say q(<p>Elapsed time: <span id="locus_alignment_elapsed">0</span> seconds.</p>);
	say q(</div></div>);
	say q(<p class="comment">Results will appear automatically when processing finishes. )
	  . q(There is no need to refresh this page.</p>);
	say q(<p><button type="button" id="locus_alignment_retry" )
	  . q(class="button" style="display:none">Retry connection</button></p>);
	say q(</div></div>);
	return;
}

sub _print_variation_results {
	my ( $self, $locus, $records, $options ) = @_;
	my $locus_info = $self->{'datastore'}->get_locus_info($locus);
	my $data_type  = $locus_info->{'data_type'};
	my $sites      = $options->{'sites'} // get_site_stats( $records, { data_type => $data_type } );
	my $summary    = get_alignment_summary( $sites, { data_type => $data_type } );
	$self->_print_variation_summary( $locus, $summary );
	$self->_print_variation_landscape(
		$locus, $sites,
		{
			%$options, data_type => $data_type
		}
	);
	my %freqs;

	foreach my $site (@$sites) {
		my $counts = $site->{'counts'};
		next if keys %$counts < 2;
		$freqs{ $site->{'position'} } = $counts;
	}
	if ( keys %freqs ) {
		my ( $buffer, undef ) = $self->get_freq_table( \%freqs, $locus_info );
		if ($buffer) {
			say q(<details class="locus_variation_details">);
			say q(<summary>Detailed residue frequency table</summary>);
			say $buffer;
			say q(</details>);
		}
	}
	$self->_print_variation_downloads( $records, $sites, $data_type );
	return;
}

sub _print_variation_summary {
	my ( $self, $locus, $summary ) = @_;
	my $cleaned = $self->clean_locus($locus);
	my $length  = $summary->{'alignment_length'};
	my @items   = (
		[ 'Allele definitions',           $summary->{'sequence_count'} ],
		[ 'Alignment positions',          $length ],
		[ 'Substitution-polymorphic',     $summary->{'substitution_polymorphic'} ],
		[ 'Fully conserved',              $summary->{'fully_conserved'} ],
		[ 'Positions with gaps',          $summary->{'positions_with_gaps'} ],
		[ 'Positions with ambiguity',     $summary->{'positions_with_ambiguity'} ],
		[ 'Positions without valid data', $summary->{'positions_without_valid_data'} ],
		[ 'Mean entropy (bits)',          _format_variation_value( $summary->{'mean_entropy'},   3 ) ],
		[ 'Mean pairwise diversity',      _format_variation_value( $summary->{'mean_diversity'}, 3 ) ]
	);
	push @items, [ 'Positions with stops', $summary->{'positions_with_stops'} ]
	  if $summary->{'positions_with_stops'};
	say q(<div class="box">);
	say qq(<h3>$cleaned</h3>);
	say q(<div class="locus_variation_summary">);

	foreach my $item (@items) {
		say q(<div class="locus_variation_stat">);
		say qq(<span class="locus_variation_stat_label">$item->[0]</span>);
		say qq(<strong>$item->[1]</strong>);
		say q(</div>);
	}
	say q(</div>);
	say q(<p class="comment">Statistics describe the selected allele definitions, )
	  . q(not isolate frequencies. Position categories may overlap. )
	  . q(Mean statistics exclude positions where the metric is undefined.</p>);
	say q(</div>);
	return;
}

sub _get_variation_landscape_data {
	my ( $self, $locus, $sites, $options ) = @_;
	my $resource = {
		db        => $self->{'instance'},
		page      => 'plugin',
		name      => 'LocusExplorer',
		analysis  => 'snp',
		function  => 'siteExplorer',
		locus     => $locus,
		operation => $options->{'operation'} // 'align',
	};
	foreach my $key (qw(job_id resource_id)) {
		$resource->{$key} = $options->{$key}
		  if defined $options->{$key};
	}
	my $data = {
		data_type => $options->{'data_type'},
		sites     => $self->_get_landscape_site_data($sites),
		resource  => $resource,
		script    => $self->{'system'}->{'script_name'}
	};
	if ( defined $options->{'unique_sites'} ) {
		$data->{'unique_sites'} =
		  $self->_get_landscape_site_data( $options->{'unique_sites'} );
		$data->{'summaries'} = {
			alleles  => get_alignment_summary( $sites,                     { data_type => 'peptide' } ),
			proteins => get_alignment_summary( $options->{'unique_sites'}, { data_type => 'peptide' } )
		};
	}
	return $data;
}

sub _get_landscape_site_data {
	my ( $self, $sites ) = @_;
	my @fields = qw(
	  position counts sequence_count valid_count
	  gap_count ambiguous_count stop_count
	  coverage conservation entropy diversity
	  gap_proportion ambiguous_proportion stop_proportion
	  consensus
	);
	my @data;

	foreach my $site (@$sites) {
		my %row;
		foreach my $field (@fields) {
			$row{$field} = $site->{$field};
		}
		push @data, \%row;
	}
	return \@data;
}

sub _get_variation_json {
	my ( $self, $data ) = @_;
	my $json = JSON->new->ascii->encode($data);
	$json =~ s/</\\u003c/gx;
	$json =~ s/>/\\u003e/gx;
	$json =~ s/&/\\u0026/gx;
	return $json;
}

sub _get_variation_statistics_rows {
	my ( $self, $sites ) = @_;
	my @fields = qw(
	  position consensus sequence_count valid_count
	  gap_count ambiguous_count stop_count
	  coverage conservation entropy diversity
	  gap_proportion ambiguous_proportion stop_proportion
	);
	my @rows = (
		[
			'Alignment position',
			'Consensus residue',
			'Sequence count',
			'Valid count',
			'Gap count',
			'Ambiguous count',
			'Stop count',
			'Coverage',
			'Conservation',
			'Entropy (bits)',
			'Pairwise diversity',
			'Gap proportion',
			'Ambiguous proportion',
			'Stop proportion'
		]
	);

	foreach my $site (@$sites) {
		push @rows, [ map { $site->{$_} } @fields ];
	}
	return \@rows;
}

sub _get_variation_residue_rows {
	my ( $self, $sites ) = @_;
	my %residues;
	foreach my $site (@$sites) {
		$residues{$_} = 1 foreach keys %{ $site->{'counts'} };
	}
	my @residues = sort keys %residues;
	my @rows     = ( [ 'Alignment position', @residues ] );
	foreach my $site (@$sites) {
		push @rows, [ $site->{'position'}, map { $site->{'counts'}->{$_} // 0 } @residues ];
	}
	return \@rows;
}

sub _print_variation_landscape {
	my ( $self, $locus, $sites, $options ) = @_;
	return if !@$sites;
	my $length = scalar @$sites;
	my $data   = $self->_get_variation_landscape_data( $locus, $sites, $options );
	my $json   = $self->_get_variation_json($data);
	say q(<div class="box locus_variation_landscape">);
	if ( defined $options->{'unique_sites'} ) {
		say q(<h3>Protein variation landscape</h3>);
		$self->_print_protein_weighting_controls;
	} else {
		say q(<h3>Variation landscape</h3>);
	}
	say q(<div class="locus_variation_controls">);
	say q(<label>Metric <select class="variation_metric">);
	say q(<option value="entropy">Shannon entropy</option>);
	say q(<option value="conservation">Conservation</option>);
	say q(<option value="diversity">Pairwise diversity</option>);
	say q(<option value="gap_proportion">Gap proportion</option>);
	say q(<option value="ambiguous_proportion">Ambiguous proportion</option>);
	say q(<option value="coverage">Coverage</option>);
	say q(<option value="stop_proportion">Stop proportion</option>)
	  if $options->{'data_type'} eq 'peptide';
	say q(</select></label>);
	say q(<label>Smoothing <select class="variation_window">);
	say q(<option value="1">Individual positions</option>);

	foreach my $window (qw(5 15 31 101)) {
		say qq(<option value="$window">$window positions</option>);
	}
	say q(</select></label>);
	say q(</div>);
	say q(<div class="variation_chart"></div>);
	say q(<p class="comment">Select a chart position to inspect its residue composition. )
	  . q(All coordinates refer to alignment positions.</p>);
	$self->_print_residue_map_controls($length);
	$self->_print_selected_site_panel;
	$self->_print_region_finder( $length, $options->{'data_type'} );
	say qq(<script type="application/json" class="variation_data">$json</script>);
	say q(</div>);
	return;
}

sub _get_variation_fasta_files {
	my ( $self, $prefix, $records, $sites, $data_type ) = @_;
	my $majority = get_consensus_from_sites(
		$sites,
		{
			data_type => $data_type,
			mode      => 'majority'
		}
	);
	my @files = (
		{
			filename => "${prefix}_alignment.fasta",
			label    => 'Sequence alignment',
			records  => $records
		},
		{
			filename => "${prefix}_consensus.fasta",
			label    => 'Majority-rule consensus',
			records  => [
				{
					id       => 'majority_consensus',
					sequence => $majority
				}
			]
		}
	);
	if ( $data_type eq 'DNA' ) {
		my $iupac = get_consensus_from_sites(
			$sites,
			{
				data_type => 'DNA',
				mode      => 'iupac'
			}
		);
		push @files,
		  {
			filename => "${prefix}_iupac.fasta",
			label    => 'IUPAC consensus',
			records  => [
				{
					id       => 'iupac_consensus',
					sequence => $iupac
				}
			]
		  };
	}
	return \@files;
}

sub _print_region_finder {
	my ( $self, $length, $data_type ) = @_;
	say q(<section class="variation_region_finder">);
	say q(<h3>Region finder</h3>);
	say q(<div class="locus_variation_controls">);
	say q(<label>Region type <select class="variation_region_type">);
	say q(<option value="conserved">Conserved regions</option>);
	say q(<option value="variable">Variable regions</option>);
	say q(</select></label></div>);
	say q(<div class="variation_region_controls">);
	$self->_print_region_threshold(
		{
			label => 'Minimum conservation (%)',
			class => 'region_min_conservation',
			min   => 0,
			max   => 100,
			step  => 0.1,
			value => 99
		}
	);
	$self->_print_region_threshold(
		{
			label  => 'Minimum entropy (bits)',
			class  => 'region_min_entropy',
			min    => 0,
			max    => $data_type eq 'DNA' ? 2 : 4.322,
			step   => 0.001,
			value  => 0.5,
			hidden => 1
		}
	);
	$self->_print_region_threshold(
		{
			label => 'Minimum coverage (%)',
			class => 'region_min_coverage',
			min   => 0,
			max   => 100,
			step  => 0.1,
			value => 95
		}
	);
	$self->_print_region_threshold(
		{
			label => 'Maximum gaps (%)',
			class => 'region_max_gaps',
			min   => 0,
			max   => 100,
			step  => 0.1,
			value => 0
		}
	);
	$self->_print_region_threshold(
		{
			label => 'Minimum length',
			class => 'region_min_length',
			min   => 1,
			max   => $length,
			step  => 1,
			value => $length < 15 ? $length : 15
		}
	);
	say q(</div>);
	say q(<p class="comment">Every position in a region must meet the selected thresholds. )
	  . q(Regions are reported using alignment coordinates.</p>);
	say q(<div class="variation_region_overview"></div>);
	say q(<p class="variation_region_status" role="status"></p>);
	say q(<div class="variation_region_results scrollable"></div>);
	say q(<p><button type="button" class="variation_region_download">)
	  . q(<span class="fas fa-download" aria-hidden="true"></span> )
	  . q(Download region statistics</button></p>);
	say q(</section>);
	return;
}

sub _print_region_threshold {
	my ( $self, $options ) = @_;
	my $hidden = $options->{'hidden'} ? ' hidden' : q();
	say qq(<label class="variation_region_threshold"$hidden>);
	say qq(<span>$options->{'label'}</span>);
	say qq(<input type="number" class="$options->{'class'}" )
	  . qq(min="$options->{'min'}" max="$options->{'max'}" )
	  . qq(step="$options->{'step'}" value="$options->{'value'}">);
	say q(</label>);
	return;
}

sub _print_residue_map_controls {
	my ( $self, $length ) = @_;
	say q(<section class="locus_residue_map_section">);
	say q(<h3>Residue variation map</h3>);
	say q(<div class="locus_variation_controls">);
	say q(<button type="button" class="variation_previous" )
	  . q(aria-label="Previous alignment region">)
	  . q(<span class="fas fa-chevron-left" aria-hidden="true"></span></button>);
	say q(<label>Alignment position )
	  . qq(<input type="number" class="variation_position" min="1" max="$length" value="1"></label>);
	say q(<button type="button" class="variation_next" )
	  . q(aria-label="Next alignment region">)
	  . q(<span class="fas fa-chevron-right" aria-hidden="true"></span></button>);
	say q(<label>Window <select class="variation_map_width">);

	foreach my $width (qw(25 50 100)) {
		say qq(<option value="$width">$width positions</option>);
	}
	say q(</select></label>);
	say q(<label><input type="checkbox" class="variation_labels" checked> Residue labels</label>);
	say q(</div>);
	say q(<div class="variation_legend"></div>);
	say q(<div class="variation_region"></div>);
	say q(<div class="variation_map"></div>);
	say q(</section>);
	return;
}

sub _print_selected_site_panel {
	my ($self) = @_;
	say q(<section class="variation_site_panel">);
	say q(<h3 class="variation_site_heading">Selected position</h3>);
	say q(<div class="variation_site_stats"></div>);
	say q(<p class="comment variation_inspection_hint" hidden>)
	  . q(Select a residue to inspect its allele or protein membership.</p>);
	say q(<div class="variation_site_counts"></div>);
	say q(<section class="variation_site_inspection" hidden>);
	say q(<h4 class="variation_inspection_heading"></h4>);
	say q(<p class="variation_inspection_status" role="status"></p>);
	say q(<div class="variation_inspection_members"></div>);
	say q(<div class="variation_inspection_navigation"></div>);
	say q(<div class="variation_protein_members" hidden></div>);
	say q(<div class="locus_variation_controls">);
	say q(<button type="button" class="variation_inspection_copy" disabled>)
	  . q(<span class="fas fa-copy" aria-hidden="true"></span> Copy displayed IDs</button>);
	say q(<button type="button" class="variation_inspection_profiles" disabled>)
	  . q(Calculate scheme profiles</button>);
	say q(</div>);
	say q(<p class="variation_copy_status" role="status"></p>);
	say q(<div class="variation_profile_results"></div>);
	say q(</section>);
	say q(<p><a class="variation_site_link" hidden>)
	  . q(Open standalone Site Explorer )
	  . q(<span class="fas fa-chevron-right" aria-hidden="true"></span></a></p>);
	say q(</section>);
	return;
}

sub _format_variation_value {
	my ( $value, $places ) = @_;
	return defined $value
	  ? BIGSdb::Utils::decimal_place( $value, $places )
	  : '-';
}

sub _print_translation_summary {
	my ( $self, $locus, $resources ) = @_;
	my $summary       = $resources->{'summary'};
	my $metadata      = $resources->{'metadata'};
	my $cleaned       = $self->clean_locus($locus);
	my $allele_count  = $summary->{'allele_count'};
	my $protein_count = $summary->{'aligned_protein_count'};
	my $alleles_per_protein =
	  $protein_count
	  ? BIGSdb::Utils::decimal_place( $summary->{'translated_allele_count'} / $protein_count, 2 )
	  : '-';
	my $length_range = '-';

	if ( defined $summary->{'min_length'} ) {
		$length_range =
		  $summary->{'min_length'} == $summary->{'max_length'}
		  ? "$summary->{'min_length'} aa"
		  : "$summary->{'min_length'}-$summary->{'max_length'} aa";
	}
	my $mean_length =
	  defined $summary->{'mean_length'}
	  ? BIGSdb::Utils::decimal_place( $summary->{'mean_length'}, 2 )
	  : '-';
	say q(<div class="box" id="translation_summary">);
	say qq(<h3>$cleaned</h3>);
	say qq(<p>ORF: $metadata->{'orf'}; ) . qq(genetic code: $metadata->{'translation_table'}.</p>);
	my @rows = (
		[ 'Allele definitions',              $allele_count ],
		[ 'Distinct non-empty proteins',     $protein_count ],
		[ 'Mean alleles per protein',        $alleles_per_protein ],
		[ 'Protein length range',            $length_range ],
		[ 'Mean protein length (aa)',        $mean_length ],
		[ 'Non-empty translations',          $summary->{'translated_allele_count'} ],
		[ 'Empty translations',              $summary->{'empty_translation_count'} ],
		[ 'Alleles with internal stops',     $summary->{'alleles_with_internal_stops'} ],
		[ 'Alleles with terminal stops',     $summary->{'alleles_with_terminal_stop'} ],
		[ 'Alleles with ambiguous residues', $summary->{'alleles_with_ambiguity'} ],
		[ 'Alleles with incomplete codons',  $summary->{'alleles_with_incomplete_codon'} ]
	);
	say q(<table class="resultstable">);
	say q(<thead><tr><th>Statistic</th><th>Value</th></tr></thead><tbody>);
	my $td = 1;

	foreach my $row (@rows) {
		say qq(<tr class="td$td"><td>$row->[0]</td><td>$row->[1]</td></tr>);
		$td = $td == 1 ? 2 : 1;
	}
	say q(</tbody></table>);
	say q(<p class="comment">Protein representation is calculated from allele definitions, )
	  . q(not isolate frequencies. Translation quality categories may overlap.</p>);
	say q(</div>);
	return;
}

sub _print_translation_downloads {
	my ( $self, $resources ) = @_;
	my $prefix      = BIGSdb::Utils::get_random();
	my $groups      = $resources->{'protein_groups'};
	my @fasta_files = (
		{
			filename => "${prefix}_translated.fasta",
			label    => 'Translated allele sequences',
			records  => $self->_get_translated_allele_records($groups)
		},
		{
			filename => "${prefix}_proteins.fasta",
			label    => 'Distinct non-empty protein sequences',
			records  => [ grep { length $_->{'sequence'} } @$groups ]
		},
		{
			filename => "${prefix}_aligned.fasta",
			label    => 'Aligned protein sequences',
			records  => $resources->{'alignment'}
		}
	);
	my @text_files = (
		{
			filename => "${prefix}_membership.txt",
			label    => 'Protein group membership',
			rows     => $self->_get_protein_membership_rows($groups)
		},
		{
			filename => "${prefix}_translation_stats.txt",
			label    => 'Per-allele translation statistics',
			rows     => $self->_get_translation_stats_rows( $resources->{'translation_stats'} )
		},
		{
			filename => "${prefix}_summary.txt",
			label    => 'Translation summary',
			rows     => $self->_get_translation_summary_rows($resources)
		}
	);
	$self->_add_protein_variation_files( $prefix, $resources, \@fasta_files, \@text_files );
	$self->_print_analysis_downloads( \@fasta_files, \@text_files );
	return;
}

sub _print_variation_downloads {
	my ( $self, $records, $sites, $data_type ) = @_;
	return if !@$sites;
	my $prefix      = BIGSdb::Utils::get_random();
	my $fasta_files = $self->_get_variation_fasta_files( $prefix, $records, $sites, $data_type );
	my $text_files  = [
		{
			filename => "${prefix}_positions.txt",
			label    => 'Alignment position statistics',
			rows     => $self->_get_variation_statistics_rows($sites)
		},
		{
			filename => "${prefix}_residues.txt",
			label    => 'Residue counts by position',
			rows     => $self->_get_variation_residue_rows($sites)
		}
	];
	$self->_print_analysis_downloads( $fasta_files, $text_files );
	return;
}

sub _print_analysis_downloads {
	my ( $self, $fasta_files, $text_files ) = @_;
	my @buffer;
	foreach my $file (@$fasta_files) {
		next if !@{ $file->{'records'} };
		next
		  if !$self->_write_analysis_fasta( $file->{'filename'}, $file->{'records'} );
		push @buffer,
		  $self->get_file_output(
			{
				filename    => $file->{'filename'},
				description => $file->{'label'}
			}
		  );
	}
	foreach my $file (@$text_files) {
		next
		  if !$self->_write_overview_file( $file->{'filename'}, $file->{'rows'} );
		push @buffer,
		  $self->get_file_output(
			{
				filename    => $file->{'filename'},
				description => $file->{'label'}
			}
		  );
	}
	return if !@buffer;
	say q(<div class="box" id="resultsfooter">);
	say q(<h3>Downloads</h3>);
	say q(<div class="grid scrollable">);
	say $_ foreach @buffer;
	say q(</div><div style="clear:both"></div></div>);
	return;
}

sub _print_completed_translation {
	my ( $self, $job_id, $task ) = @_;
	my $resources = $self->_get_translation_resources($job_id);
	return if !$resources;
	my $locus = $task->{'params'}->{'locus'};
	$self->_print_translation_summary( $locus, $resources );
	$self->_print_protein_groups($resources);
	$self->_print_protein_variation( $locus, $resources, $job_id );
	$self->_print_protein_alignment($resources);
	$self->_print_translation_downloads($resources);
	return 1;
}

sub _print_protein_groups {
	my ( $self, $resources ) = @_;
	my $groups = $resources->{'protein_groups'};
	my $total  = $resources->{'summary'}->{'allele_count'};
	return if !@$groups;
	say q(<div class="box" id="protein_groups">);
	say q(<h3>Protein groups</h3>);
	say q(<p>Identical translated sequences are grouped together. )
	  . q(Group identifiers are specific to this analysis.</p>);
	my $display_count = @$groups;
	$display_count = MAX_DISPLAY_PROTEIN_GROUPS
	  if $display_count > MAX_DISPLAY_PROTEIN_GROUPS;

	if ( $display_count < @$groups ) {
		say qq(<p>Showing the $display_count most highly represented groups. )
		  . q(Download the complete group membership below.</p>);
	}
	say q(<div class="scrollable">);
	say q(<table class="resultstable tablesorter">);
	say q(<thead><tr><th>Protein group</th><th>Alleles</th>)
	  . q(<th>Percentage</th><th>Length (aa)</th><th>Allele IDs</th></tr></thead><tbody>);
	my $td = 1;
	foreach my $i ( 0 .. $display_count - 1 ) {
		my $group      = $groups->[$i];
		my $length     = length $group->{'sequence'};
		my $weight     = $group->{'weight'};
		my $percentage = BIGSdb::Utils::decimal_place( 100 * $weight / $total, 2 );
		my @allele_ids = @{ $group->{'allele_ids'} };
		my $truncated  = @allele_ids > 10;
		splice @allele_ids, 10 if $truncated;
		my $alleles = join ', ', @allele_ids;
		$alleles .= ', ...' if $truncated;
		$alleles = CGI::escapeHTML($alleles);
		say qq(<tr class="td$td"><td>$group->{'id'}</td>)
		  . qq(<td>$weight</td><td>$percentage</td><td>$length</td>)
		  . qq(<td>$alleles</td></tr>);
		$td = $td == 1 ? 2 : 1;
	}
	say q(</tbody></table></div></div>);
	return;
}

sub _print_protein_weighting_controls {
	my ($self) = @_;
	say q(<div class="locus_variation_controls">);
	say q(<label>Weighting <select class="variation_weighting">);
	say q(<option value="alleles">Allele definitions</option>);
	say q(<option value="proteins">Distinct proteins</option>);
	say q(</select></label>);
	say q(</div>);
	say q(<p class="comment variation_weighting_description"></p>);
	say q(<div class="locus_variation_summary variation_weighted_summary"></div>);
	return;
}

sub _add_protein_variation_files {
	my ( $self, $prefix, $resources, $fasta_files, $text_files ) = @_;
	my @datasets = (
		{
			suffix => 'allele_weighted',
			label  => 'Allele-weighted',
			sites  => $resources->{'site_stats'}
		},
		{
			suffix => 'protein_weighted',
			label  => 'Unique-protein-weighted',
			sites  => $resources->{'unique_site_stats'}
		}
	);
	foreach my $dataset (@datasets) {
		my $sites  = $dataset->{'sites'};
		my $suffix = $dataset->{'suffix'};
		my $label  = $dataset->{'label'};
		next if !@$sites;
		push @$text_files,
		  {
			filename => "${prefix}_${suffix}_positions.txt",
			label    => "$label position statistics",
			rows     => $self->_get_variation_statistics_rows($sites)
		  };
		push @$text_files,
		  {
			filename => "${prefix}_${suffix}_residues.txt",
			label    => "$label residue counts",
			rows     => $self->_get_variation_residue_rows($sites)
		  };
		my $consensus = get_consensus_from_sites(
			$sites,
			{
				data_type => 'peptide',
				mode      => 'majority'
			}
		);
		push @$fasta_files,
		  {
			filename => "${prefix}_${suffix}_consensus.fasta",
			label    => "$label consensus",
			records  => [
				{
					id       => "${suffix}_consensus",
					sequence => $consensus
				}
			]
		  };
	}
	return;
}

sub _print_protein_variation {
	my ( $self, $locus, $resources, $job_id ) = @_;
	my $sites        = $resources->{'site_stats'};
	my $unique_sites = $resources->{'unique_site_stats'};
	return if !@$sites;
	if ( @$sites != @$unique_sites ) {
		$logger->error('Inconsistent protein site statistics');
		return;
	}
	$self->_print_variation_landscape(
		$locus, $sites,
		{
			data_type    => 'peptide',
			unique_sites => $unique_sites,
			job_id       => $job_id,
			operation    => 'translate'
		}
	);
	return;
}

sub _print_protein_alignment {
	my ( $self, $resources ) = @_;
	my $records = $resources->{'alignment'};
	my $sites   = $resources->{'site_stats'};
	say q(<div class="box" id="protein_alignment">);
	say q(<h3>Protein alignment</h3>);
	if ( !@$records ) {
		say q(<p>No non-empty translated sequences are available for alignment.</p>);
		say q(</div>);
		return;
	}
	my $display_count = @$records;
	$display_count = MAX_DISPLAY_ALIGNMENT_ROWS
	  if $display_count > MAX_DISPLAY_ALIGNMENT_ROWS;
	if ( $display_count < @$records ) {
		say qq(<p>Showing $display_count of )
		  . scalar(@$records)
		  . q( distinct proteins. The complete alignment is available to download.</p>);
	}
	my $consensus = join q(),
	  map { $_->{'gap_count'} == $_->{'sequence_count'} ? '-' : $_->{'consensus'} // 'X' } @$sites;
	my $width = $self->{'prefs'}->{'alignwidth'} // 100;
	$width = 100
	  if !BIGSdb::Utils::is_int($width) || $width < 1;
	my $length = length $consensus;
	say q(<div class="scrollable"><pre>);
	for ( my $start = 0 ; $start < $length ; $start += $width ) {
		my $end = $start + $width;
		$end = $length if $end > $length;
		my $segment = substr( $consensus, $start, $width );
		printf "%-20s %s\n", 'Alignment position', ( $start + 1 ) . "-$end";
		printf "%-20s %s\n", 'Consensus', $segment;
		foreach my $i ( 0 .. $display_count - 1 ) {
			my $record   = $records->[$i];
			my $label    = "$record->{'id'} ($record->{'weight'})";
			my $sequence = substr( $record->{'sequence'}, $start, $width );
			printf "%-20s %s\n", $label, $self->_get_highlighted_protein_segment( $sequence, $segment );
		}
		say q();
	}
	say q(</pre></div>);
	say q(<p class="comment">Numbers in parentheses indicate the number of allele definitions )
	  . q(encoding each protein. Differences from the allele-weighted consensus are highlighted.</p>);
	say q(</div>);
	return;
}

sub _get_highlighted_protein_segment {
	my ( $self, $sequence, $consensus ) = @_;
	my $buffer = q();
	for my $i ( 0 .. length($sequence) - 1 ) {
		my $residue = uc substr( $sequence, $i, 1 );
		my $major   = substr( $consensus, $i, 1 );
		if ( $residue eq $major ) {
			$buffer .= $residue;
		} else {
			$buffer .= qq(<strong class="protein_difference">$residue</strong>);
		}
	}
	return $buffer;
}

sub _get_gc_histogram {
	my ( $self, $stats ) = @_;
	my $counts = $stats->{'gc_counts'};
	my @bins   = sort { $a <=> $b } keys %$counts;
	return [] if !@bins;
	my @data;
	foreach my $bin ( $bins[0] .. $bins[-1] ) {
		my $upper = $bin + 1;
		push @data,
		  {
			label => "$bin-$upper",
			value => $counts->{$bin} // 0
		  };
	}
	return \@data;
}

sub _get_composition_data {
	my ( $self, $context, $stats ) = @_;
	my @residues =
	  $context->{'locus_info'}->{'data_type'} eq 'DNA'
	  ? qw(A C G T)
	  : qw(A C D E F G H I K L M N P Q R S T V W Y);
	return [] if !$stats->{'valid_count'};
	my @data;
	foreach my $residue (@residues) {
		my $count = $stats->{'counts'}->{$residue} // 0;
		push @data,
		  {
			label => $residue,
			value => 100 * $count / $stats->{'valid_count'},
			count => $count
		  };
	}
	return \@data;
}

sub _get_registration_data {
	my ( $self, $records ) = @_;
	my %dates;
	foreach my $record (@$records) {
		my $date = $record->{'date_entered'} // q();
		next if $date !~ /\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z/x;
		$dates{$date}++;
	}
	my @dates = sort keys %dates;
	return [] if !@dates;
	my $start = $self->_get_registration_timestamp( $dates[0] );
	my $end   = $self->_get_registration_timestamp( $dates[-1] );
	my $days  = ( $end - $start ) / 86400;
	my $resolution =
		$days <= 90   ? 'day'
	  : $days <= 1826 ? 'month'
	  :                 'year';
	my $label_length =
		$resolution eq 'day'   ? 10
	  : $resolution eq 'month' ? 7
	  :                          4;
	my %periods;

	foreach my $date (@dates) {
		my $period = substr $date, 0, $label_length;
		$periods{$period} += $dates{$date};
	}
	my @data;
	my $cumulative = 0;
	my $period     = substr $dates[0],  0, $label_length;
	my $last       = substr $dates[-1], 0, $label_length;
	while ( $period le $last ) {
		my $count = $periods{$period} // 0;
		$cumulative += $count;
		push @data,
		  {
			label => $period,
			value => $cumulative,
			count => $count
		  };
		$period = $self->_get_next_registration_period( $period, $resolution );
	}
	return \@data;
}

sub _get_registration_timestamp {
	my ( $self, $date ) = @_;
	my ( $year, $month, $day ) = split /-/x, $date;
	return timegm( 0, 0, 0, $day, $month - 1, $year );
}

sub _get_next_registration_period {
	my ( $self, $period, $resolution ) = @_;
	if ( $resolution eq 'year' ) {
		return sprintf '%04d', $period + 1;
	}
	if ( $resolution eq 'month' ) {
		my ( $year, $month ) = split /-/x, $period;
		$month++;
		if ( $month > 12 ) {
			$month = 1;
			$year++;
		}
		return sprintf '%04d-%02d', $year, $month;
	}
	my $timestamp = $self->_get_registration_timestamp($period) + 86400;
	my @date      = gmtime $timestamp;
	return sprintf '%04d-%02d-%02d', $date[5] + 1900, $date[4] + 1, $date[3];
}

sub _print_overview_charts {
	my ( $self, $charts ) = @_;
	return if !@$charts;
	say q(<div class="box locus_explorer_chart_panel">);
	say q(<div class="locus_explorer_charts">);
	foreach my $chart (@$charts) {
		say q(<section class="locus_explorer_chart">);
		say qq(<h3>$chart->{'title'}</h3>);
		say qq(<div id="$chart->{'id'}"></div>);
		if ( $chart->{'id'} eq 'locus_registration_chart' ) {
			say q(<p class="comment">Cumulative registrations of currently selected )
			  . q(alleles. This does not reconstruct historical database size.</p>);
		}
		if ( $chart->{'id'} eq 'locus_composition_chart' ) {
			say q(<p class="comment">Proportions calculated using unambiguous residues.</p>);
		}
		say q(</section>);
	}
	say q(</div></div>);
	say q(<script>);
	say q[$(function () {];
	foreach my $chart (@$charts) {
		say $self->_get_overview_chart_javascript($chart);
	}
	say q[});];
	say q(</script>);
	return;
}

sub _get_overview_chart_javascript {
	my ( $self, $chart ) = @_;
	my $config = {
		bindto => "#$chart->{'id'}",
		data   => {
			json => $chart->{'data'},
			keys => {
				x     => 'label',
				value => ['value']
			},
			names => {
				value => $chart->{'y_label'}
			},
			type => $chart->{'type'}
		},
		axis => {
			x => {
				type  => 'category',
				label => {
					text     => $chart->{'x_label'},
					position => 'outer-center'
				},
				tick => {
					multiline => JSON::false,
					rotate    => -45,
					culling   => JSON::true
				},
				height => 80
			},
			y => {
				min   => 0,
				label => {
					text     => $chart->{'y_label'},
					position => 'outer-middle'
				},
				padding => { bottom => 0 }
			}
		},
		legend => {
			show => JSON::false
		},
		size => {
			height => 300
		},
		padding => {
			right => 25
		}
	};
	if ( $chart->{'type'} eq 'bar' ) {
		$config->{'bar'} = { width => { ratio => 0.85 } };
	}
	if ( $chart->{'type'} eq 'line' ) {
		$config->{'point'} = { show => JSON::false };
	}
	my $json = encode_json($config);
	return "bb.generate($json);";
}

sub _print_overview_downloads {
	my ( $self, $context, $records, $stats, $charts ) = @_;
	my $prefix = BIGSdb::Utils::get_random();
	my @files  = (
		{
			filename => "${prefix}_summary.txt",
			label    => 'Summary statistics',
			rows     => $self->_get_overview_summary_rows( $context, $stats )
		},
		{
			filename => "${prefix}_alleles.txt",
			label    => 'Per-allele statistics',
			rows     => $self->_get_overview_allele_rows( $records, $stats )
		},
		{
			filename => "${prefix}_charts.txt",
			label    => 'Chart data',
			rows     => $self->_get_overview_chart_rows($charts)
		}
	);
	my @buffer;
	foreach my $file (@files) {
		my $success = $self->_write_overview_file( $file->{'filename'}, $file->{'rows'} );
		next if !$success;
		push @buffer,
		  $self->get_file_output(
			{
				filename    => $file->{'filename'},
				description => $file->{'label'}
			}
		  );
	}
	return if !@buffer;
	say q(<div class="box" id="resultsfooter">);
	say q(<h2>Downloads</h2>);
	say q(<div class="grid scrollable">);
	say $_ foreach @buffer;
	say q(</div><div style="clear:both"></div></div>);
	return;
}

sub _get_overview_summary_rows {
	my ( $self, $context, $stats ) = @_;
	my @rows = ( [ 'Statistic', 'Value' ], [ 'Locus', $context->{'locus'} ] );
	push @rows, @{ $self->_get_overview_summary( $context, $stats ) };
	foreach my $residue ( sort keys %{ $stats->{'counts'} } ) {
		push @rows, [ "Residue count ($residue)", $stats->{'counts'}->{$residue} ];
	}
	push @rows, [ 'Gap characters', $stats->{'gap_count'} ];
	return \@rows;
}

sub _get_overview_allele_rows {
	my ( $self, $records, $stats ) = @_;
	my %dates = map { $_->{'id'} => $_->{'date_entered'} } @$records;
	my @rows =
	  ( [ 'Allele', 'Length', 'GC (%)', 'Ambiguous residues', 'Gap characters', 'Stop characters', 'Date entered' ] );
	foreach my $record ( @{ $stats->{'sequence_stats'} } ) {
		my $gc =
		  defined $record->{'gc_proportion'}
		  ? BIGSdb::Utils::decimal_place( 100 * $record->{'gc_proportion'}, 4 )
		  : q();
		push @rows,
		  [
			$record->{'id'},              $record->{'length'},    $gc,
			$record->{'ambiguous_count'}, $record->{'gap_count'}, $record->{'stop_count'},
			$dates{ $record->{'id'} } // q()
		  ];
	}
	return \@rows;
}

sub _get_overview_chart_rows {
	my ( $self, $charts ) = @_;
	my @rows = ( [ 'Chart', 'Category', 'Value', 'Count' ] );
	foreach my $chart (@$charts) {
		foreach my $datum ( @{ $chart->{'data'} } ) {
			push @rows, [ $chart->{'title'}, $datum->{'label'}, $datum->{'value'}, $datum->{'count'} // q() ];
		}
	}
	return \@rows;
}

sub _write_overview_file {
	my ( $self, $filename, $rows ) = @_;
	my $path = "$self->{'config'}->{'tmp_dir'}/$filename";
	if ( !open( my $fh, '>:encoding(UTF-8)', $path ) ) {
		$logger->error("Cannot open $path for writing: $!");
		return;
	} else {
		foreach my $row (@$rows) {
			say $fh join "\t", map { $_ // q() } @$row;
		}
		if ( !close $fh ) {
			$logger->error("Cannot close $path: $!");
			return;
		}
	}
	return 1;
}

sub _write_analysis_fasta {
	my ( $self, $filename, $records ) = @_;
	my $path = "$self->{'config'}->{'tmp_dir'}/$filename";
	if ( !open( my $fh, '>:encoding(UTF-8)', $path ) ) {
		$logger->error("Cannot open $path for writing: $!");
		return;
	} else {
		foreach my $record (@$records) {
			say $fh ">$record->{'id'}";
			say $fh $record->{'sequence'};
		}
		if ( !close $fh ) {
			$logger->error("Cannot close $path: $!");
			return;
		}
	}
	return 1;
}

sub _print_interface {
	my ( $self, $context ) = @_;
	my $q         = $self->{'cgi'};
	my $selection = $context->{'selection'};
	my $locus     = $context->{'locus'};
	say q(<div class="box" id="queryform">);
	say $q->start_form( -id => 'locus_explorer_form' );
	$q->param( function => 'snp' );
	say $q->hidden($_) foreach qw(db page name function);
	say $q->hidden(
		-name     => 'selection_locus',
		-id       => 'selection_locus',
		-value    => $locus,
		-override => 1
	);

	foreach my $field (qw(query_file list_file)) {
		say $q->hidden(
			-name     => $field,
			-id       => $field,
			-value    => $selection->{$field} // q(),
			-override => 1
		);
	}
	say q(<div class="scrollable">);
	say q(<p><span class="query_block">);
	say q(<label for="locus" class="label">Locus:</label>);
	say $q->popup_menu(
		-name   => 'locus',
		-id     => 'locus',
		-values => $context->{'display_loci'},
		-labels => $context->{'cleaned'},
		-style  => 'min-width:16em'
	);
	say q(</span> <span class="query_block">);
	say q(<label for="selection" class="label">Allele selection:</label>);
	my @modes = ('all');
	push @modes, 'query' if $selection->{'query_file'};
	push @modes, 'custom';
	my $labels = {
		all    => 'All alleles',
		query  => 'Query results',
		custom => 'Custom selection'
	};
	say $q->popup_menu(
		-name     => 'selection',
		-id       => 'selection',
		-values   => \@modes,
		-labels   => $labels,
		-default  => $selection->{'mode'},
		-override => 1
	);
	say q(</span></p>);
	say q(<div id="custom_allele_selection">);
	say q(<p><label for="allele_paste_list">Allele identifiers</label><br />);
	say $q->textarea(
		-name     => 'allele_paste_list',
		-id       => 'allele_paste_list',
		-default  => $selection->{'paste_list'},
		-override => 1,
		-rows     => 4,
		-columns  => 40
	);
	say q(<br /><span class="comment">Separate identifiers with whitespace.</span></p>);
	say q(</div>);
	say q(<p><button type="submit" name="apply_selection" value="1" )
	  . q(id="locus_explorer_apply" class="button">Apply selection</button></p>);
	my $total_count    = scalar @{ $context->{'available'} };
	my $selected_count = scalar @{ $selection->{'allele_ids'} };
	say qq(<p><strong>$selected_count</strong> of $total_count defined alleles selected.</p>);
	say q(</div>);
	$self->_print_analysis_navigation($context);
	say $q->end_form;
	say q(</div>);
	return;
}

sub _get_seqs {
	my ( $self, $locus, $allele_ids, $options ) = @_;

	#options: count_only - don't align, just count how many sequences would be included.
	$options = {} if ref $options ne 'HASH';
	my $locus_info = $self->{'datastore'}->get_locus_info($locus);
	my @seqs;
	my $temp     = BIGSdb::Utils::get_random();
	my $tempfile = "$self->{'config'}->{'secure_tmp_dir'}/$temp.txt";
	open( my $fh, '>', $tempfile ) or $logger->error("could not open temp file $tempfile");
	my $i    = 0;
	my $data = $self->{'datastore'}->run_query( 'SELECT allele_id,sequence FROM sequences WHERE locus=?',
		$locus, { fetch => 'all_arrayref', slice => {} } );
	my %selected_id = map { $_ => 1 } @$allele_ids;

	foreach my $allele (@$data) {
		next if !$selected_id{ $allele->{'allele_id'} };
		push @seqs, $allele->{'sequence'};
		say $fh ">$allele->{'allele_id'}";
		say $fh $allele->{'sequence'};
		$i++;
	}
	close $fh;
	if ( $options->{'count_only'} ) {
		unlink $tempfile;
		return $i;
	}
	my $seq_file;
	my $aligned_file = "$self->{'config'}->{secure_tmp_dir}/$temp.aligned";
	if ( $self->_does_seq_length_vary( $locus, $allele_ids ) ) {
		if ( $options->{'print_status'} ) {
			local $| = 1;
			say q(<div class="hideonload"><p>Please wait - aligning (do not refresh) ...</p>)
			  . q(<p><span class="wait_icon fas fa-sync-alt fa-spin fa-4x"></span></p></div>);
			if ( $ENV{'MOD_PERL'} ) {
				eval { $self->{'mod_perl_request'}->rflush };
				return if $self->{'mod_perl_request'}->connection->aborted;
			}
		}
		if ( -x $self->{'config'}->{'mafft_path'} ) {
			my $threads =
			  BIGSdb::Utils::is_int( $self->{'config'}->{'mafft_threads'} )
			  ? $self->{'config'}->{'mafft_threads'}
			  : 1;
			system(
				"$self->{'config'}->{'mafft_path'} --thread $threads --quiet --preservecase $tempfile > $aligned_file");
		} elsif ( -x $self->{'config'}->{'muscle_path'} ) {
			system( $self->{'config'}->{'muscle_path'}, '-in', $tempfile, '-fastaout', $aligned_file, '-quiet' );
		} else {
			$logger->error('No aligner available.');
		}
		my $seqio_object = Bio::SeqIO->new( -file => $aligned_file, -format => 'Fasta' );
		undef @seqs;
		while ( my $seq_object = $seqio_object->next_seq ) {
			push @seqs, $seq_object->seq;
		}
		$seq_file = "$temp.aligned";
	} else {
		$seq_file = "$temp.txt";
	}
	return ( \@seqs, $seq_file, $temp );
}

sub _snp {
	my ( $self, $context ) = @_;
	say q(<h2>Polymorphic site analysis</h2>);
	my $records = $self->_get_alignment_records($context);
	if ( !@$records ) {
		$self->print_bad_status( { message => q(No sequences available for analysis.) } );
		return;
	}
	my %lengths = map { length( $_->{'sequence'} ) => 1 } @$records;
	if ( keys %lengths == 1 ) {
		$self->_print_immediate_variation( $context, $records );
		return;
	}
	my $max_sequences = $self->{'config'}->{'sequence_alignment_max_sequences'} // MAX_SEQUENCES;
	if ( @$records > $max_sequences ) {
		$self->print_bad_status(
			{
				message => q(This analysis requires sequence alignment and is limited to )
				  . qq($max_sequences sequences. Please select fewer alleles.)
			}
		);
		return;
	}
	if ( !$self->{'config'}->{'jobs_db'} ) {
		$self->print_bad_status( { message => q(The offline alignment service is not available.) } );
		return;
	}
	$self->_start_alignment( $context, $records );
	return;
}

sub _does_seq_length_vary {
	my ( $self, $locus, $allele_ids ) = @_;
	return if @$allele_ids < 2;
	my $temp_table = $self->{'datastore'}->create_temp_list_table_from_array( 'text', $allele_ids );
	my $lengths    = $self->{'datastore'}->run_query(
		'SELECT DISTINCT length(sequence) FROM sequences WHERE locus=? '
		  . "AND allele_id IN (SELECT value FROM $temp_table) LIMIT 2",
		$locus,
		{ fetch => 'col_arrayref' }
	);
	return 1 if @$lengths > 1;
	return;
}

sub get_snp_schematic {
	my ( $self, $locus, $seqs, $seq_file, $align_width, $options ) = @_;
	$options //= {};
	my $seq_count  = scalar @$seqs;
	my $locus_info = $self->{'datastore'}->get_locus_info($locus);
	my $sites      = $options->{'sites'};
	if ( !defined $sites ) {
		my $records = [ map { +{ sequence => $_ } } @$seqs ];
		$sites = get_site_stats( $records, { data_type => $locus_info->{'data_type'} } );
	}
	my $std_length = scalar @$sites;
	my $pagebuffer = q();
	my @linebuffer;
	my $ps = 0;
	my $freqs;
	for my $i ( 0 .. $std_length - 1 ) {
		if ( $i % $align_width == 0 ) {
			my $length;
			if ( ( $i + $align_width ) > $std_length ) {
				$length = $std_length;
			} else {
				$length = $i + $align_width;
			}
			foreach my $line (@linebuffer) {
				( my $test = $line ) =~ tr/\&nbsp;//d;
				next if $test eq q();
				$pagebuffer .= q(&nbsp;) x 7 . qq($line<br />\n);
			}
			undef @linebuffer;
			$pagebuffer .= $self->_get_seq_ruler( $i + 1, $length, $align_width );
			$pagebuffer .= qq(<br />\n);
		}
		my $counts = $sites->[$i]->{'counts'};
		if ( keys %$counts > 1 ) {
			$freqs->{ $i + 1 } = $counts;
			$ps++;
		}
		my $linenumber = 0;
		foreach my $base ( sort { $counts->{$b} <=> $counts->{$a} || $a cmp $b } keys %$counts ) {
			my $prop  = $counts->{$base} / $seq_count;
			my $class = $self->_get_prop_class($prop);
			if ( $seq_file || $options->{'job_id'} || $options->{'resource_id'} ) {
				my $pos = $i + 1;
				my $resource;
				if ( $options->{'job_id'} ) {
					$resource = "job_id=$options->{'job_id'}";
				} elsif ( $options->{'resource_id'} ) {
					$resource = "resource_id=$options->{'resource_id'}";
				} else {
					$resource = "file=$seq_file";
				}
				$linebuffer[$linenumber] .=
					qq(<a href="$self->{'system'}->{'script_name'}?db=$self->{'instance'}&amp;)
				  . q(page=plugin&amp;name=LocusExplorer&amp;analysis=snp&amp;function=siteExplorer&amp;)
				  . qq($resource&amp;locus=$locus&amp;pos=$pos" class="$class">$base</a>);
			} else {
				$linebuffer[$linenumber] .= qq(<span class="$class">$base</span>);
			}
			$linenumber++;
		}
		for ( my $j = $linenumber ; $j < 21 ; $j++ ) {
			$linebuffer[$j] .= q(&nbsp;);
		}
	}
	foreach my $line (@linebuffer) {
		( my $test = $line ) =~ tr/\&nbsp;//d;
		next if $test eq q();
		$pagebuffer .= q(&nbsp;) x 7 . qq($line<br />\n);
	}
	my $pluralps          = $ps != 1                                ? 's'          : '';
	my $plural            = $seq_count != 1                         ? 's'          : '';
	my $nuc_or_pep        = $locus_info->{'data_type'} eq 'peptide' ? 'amino acid' : 'nucleotide';
	my $allele_or_variant = $locus_info->{'data_type'} eq 'peptide' ? 'variant'    : 'allele';
	my $buffer =
		q(<div class="results">)
	  . qq(<p>The colour codes represent the percentage of ${allele_or_variant}s that have )
	  . qq(a particular $nuc_or_pep at each position. Click anywhere within )
	  . q(the sequence to drill down to allele and profile information. )
	  . q(The width of the display can be altered by going to the options )
	  . q(page - change this if the display goes off the page.</p>)
	  . qq(<p>$seq_count $allele_or_variant$plural included in analysis. )
	  . qq($ps polymorphic site$pluralps found.</p><p><b>Key: </b>);
	foreach my $low (qw (0 10 20 30 40 50 60 70 80 90)) {
		my $high = $low + 10;
		$buffer .= q( | ) if $low;
		$buffer .= qq(<span class="pc$high">);
		$buffer .= q(&gt;) if $low;
		$buffer .= qq($low - $high</span>);
	}
	$buffer .= qq(</p><div class="scrollable"><div class="seqmap" style="white-space:nowrap">\n);
	$buffer .= $pagebuffer;
	$buffer .= q(</div></div></div>);
	return ( $buffer, $freqs );
}

sub _get_translation_resources {
	my ( $self, $job_id ) = @_;
	my $manager = $self->{'jobManager'};
	my %resources;
	foreach my $key (
		qw(translation_stats protein_groups alignment
		site_stats unique_site_stats summary metadata)
	  )
	{
		$resources{$key} = $manager->get_job_data( $job_id, $key );
		return if !defined $resources{$key};
	}
	foreach my $key (
		qw(translation_stats protein_groups alignment
		site_stats unique_site_stats)
	  )
	{
		return if ref $resources{$key} ne 'ARRAY';
	}
	return if ref $resources{'summary'} ne 'HASH';
	return if ref $resources{'metadata'} ne 'HASH';
	return if ( $resources{'metadata'}->{'operation'} // q() ) ne 'translate';
	return \%resources;
}

sub _get_translated_allele_records {
	my ( $self, $groups ) = @_;
	my @records;
	foreach my $group (@$groups) {
		foreach my $allele_id ( @{ $group->{'allele_ids'} } ) {
			push @records,
			  {
				id       => $allele_id,
				sequence => $group->{'sequence'}
			  };
		}
	}
	return \@records;
}

sub _get_protein_membership_rows {
	my ( $self, $groups ) = @_;
	my @rows = ( [ 'Protein group', 'Allele ID', 'Protein length' ] );
	foreach my $group (@$groups) {
		my $length = length $group->{'sequence'};
		foreach my $allele_id ( @{ $group->{'allele_ids'} } ) {
			push @rows, [ $group->{'id'}, $allele_id, $length ];
		}
	}
	return \@rows;
}

sub _get_translation_stats_rows {
	my ( $self, $stats ) = @_;
	my @fields = qw(
	  id nucleotide_length coding_length protein_length
	  orf translation_table terminal_stop internal_stops
	  ambiguous_count incomplete_codon
	);
	my @rows = (
		[
			'Allele ID',
			'Nucleotide length',
			'Coding length',
			'Protein length',
			'ORF',
			'Genetic code',
			'Terminal stop',
			'Internal stops',
			'Ambiguous residues',
			'Incomplete codon length'
		]
	);
	foreach my $record (@$stats) {
		push @rows, [ map { $record->{$_} } @fields ];
	}
	return \@rows;
}

sub _get_translation_summary_rows {
	my ( $self, $resources ) = @_;
	my $summary  = $resources->{'summary'};
	my $metadata = $resources->{'metadata'};
	my @rows     = (
		[ 'Statistic',    'Value' ],
		[ 'ORF',          $metadata->{'orf'} ],
		[ 'Genetic code', $metadata->{'translation_table'} ]
	);
	foreach my $key (
		qw(allele_count translated_allele_count
		empty_translation_count alleles_with_internal_stops
		alleles_with_terminal_stop alleles_with_ambiguity
		alleles_with_incomplete_codon protein_group_count
		aligned_protein_count min_length max_length
		mean_length median_length)
	  )
	{
		push @rows, [ $key, $summary->{$key} ];
	}
	return \@rows;
}

sub _get_site_allele_ids {
	my ( $self, $resource, $site ) = @_;
	my $matching = $self->_get_records_at_site( $resource->{'records'}, $site );
	my %ids;
	foreach my $record (@$matching) {
		my $allele_ids =
			$resource->{'operation'} eq 'translate'
		  ? $record->{'allele_ids'}
		  : [ $record->{'id'} ];
		$ids{$_} = 1 foreach @$allele_ids;
	}
	return [ sort keys %ids ];
}

sub _get_site_profiles {
	my ( $self, $resource ) = @_;
	my $site = $self->_get_inspection_site($resource);
	return if !$site;
	my $allele_ids = $self->_get_site_allele_ids( $resource, $site );
	my $profiles   = $self->_get_site_profile_counts( $resource->{'locus'}, $allele_ids );
	return {
		status       => 'ok',
		position     => $site->{'position'},
		residue      => $site->{'residue'},
		allele_count => scalar @$allele_ids,
		profiles     => $profiles
	};
}

sub _get_site_profile_counts {
	my ( $self, $locus, $allele_ids ) = @_;
	my $datastore = $self->{'datastore'};
	my $schemes   = $datastore->run_query(
		'SELECT DISTINCT id,name FROM schemes JOIN scheme_members ON '
		  . 'scheme_id=schemes.id WHERE locus=? AND scheme_id IN '
		  . '(SELECT scheme_id FROM scheme_fields WHERE primary_key) ORDER BY name,id',
		$locus,
		{ fetch => 'all_arrayref', slice => {} }
	);
	return [] if !@$schemes;
	my $temp_table =
		@$allele_ids
	  ? $datastore->create_temp_list_table_from_array( 'text', $allele_ids )
	  : undef;
	my @profiles;
	foreach my $scheme (@$schemes) {
		my $counts = $self->_get_scheme_site_counts( $locus, $scheme->{'id'}, $temp_table );
		push @profiles,
		  {
			scheme_id => $scheme->{'id'},
			name      => $scheme->{'name'},
			%$counts
		  };
	}
	return \@profiles;
}

sub _get_scheme_site_counts {
	my ( $self, $locus, $scheme_id, $temp_table ) = @_;
	my $datastore = $self->{'datastore'};
	my $total     = $datastore->run_query("SELECT COUNT(*) FROM mv_scheme_$scheme_id");
	my $matching  = 0;
	if ( defined $temp_table ) {
		my $locus_name = $datastore->get_scheme_warehouse_locus_name( $scheme_id, $locus );
		my $qry = "SELECT COUNT(*) FROM mv_scheme_$scheme_id " . "WHERE $locus_name IN (SELECT value FROM $temp_table)";
		$matching = $datastore->run_query($qry);
	}
	return {
		matching   => 0 + $matching,
		total      => 0 + $total,
		proportion => $total ? $matching / $total : undef
	};
}

sub _get_site_explorer_records {
	my ( $self, $locus ) = @_;
	my $q        = $self->{'cgi'};
	my $resource = $self->_get_alignment_resource(
		{
			locus       => $locus,
			job_id      => scalar $q->param('job_id'),
			resource_id => scalar $q->param('resource_id')
		}
	);
	return if !$resource;
	return $resource->{'records'};
}

sub _get_seq_ruler {
	my ( $self, $start, $length, $width ) = @_;
	my $ruler      = '';
	my $num_labels = ( $width / 10 ) + 1;
	my @label;    # Position label every 10 bases
	push @label, $start;
	for ( my $i = 1 ; $i < $num_labels ; $i++ ) {
		my $value = $start - 1 + ( $i * 10 );
		push @label, $value if $value <= $length;
	}
	my $num_spaces = 8 - length( $label[0] );
	$ruler .= ( q(&nbsp;) x $num_spaces ) . $label[0]
	  if length($ruler) < $length;

	# First label on 1, rest on tens
	# Each label must occupy 9 characters
	for ( my $i = 1 ; $i < $num_labels ; $i++ ) {
		if ( $label[$i] ) {
			$num_spaces = 9 - length( $label[$i] );
			$label[$i] = ( q(&nbsp;) x $num_spaces ) . $label[$i];
			$ruler .= ( $label[$i] . q( ) );
		}
	}
	$ruler .= qq(\n);
	return $ruler;
}

sub _get_prop_class {

	#Return CSS class name for given proportion
	my ( $self, $prop ) = @_;
	if ( $prop <= 0.1 ) { return 'pc10' }
	if ( $prop <= 0.2 ) { return 'pc20' }
	if ( $prop <= 0.3 ) { return 'pc30' }
	if ( $prop <= 0.4 ) { return 'pc40' }
	if ( $prop <= 0.5 ) { return 'pc50' }
	if ( $prop <= 0.6 ) { return 'pc60' }
	if ( $prop <= 0.7 ) { return 'pc70' }
	if ( $prop <= 0.8 ) { return 'pc80' }
	if ( $prop <= 0.9 ) { return 'pc90' }
	return 'pc100';
}

sub _site_explorer {
	my ( $self, $locus ) = @_;
	my $q   = $self->{'cgi'};
	my $pos = $q->param('pos');
	say q(<h2>Site Explorer</h2>);
	my $records = $self->_get_site_explorer_records($locus);
	if ( ref $records ne 'ARRAY' || !@$records ) {
		$self->print_bad_status(
			{
				message => q(Sequence alignment is unavailable or has expired.),
				navbar  => 1
			}
		);
		return;
	}
	if (   !defined $pos
		|| !BIGSdb::Utils::is_int($pos)
		|| $pos < 1
		|| $pos > length $records->[0]->{'sequence'} )
	{
		$self->print_bad_status( { message => q(Invalid alignment position.), navbar => 1 } );
		return;
	}
	my $locus_info = $self->{'datastore'}->get_locus_info($locus);
	my $cleaned    = $self->clean_locus($locus);
	my $seq_count  = scalar @$records;
	say q(<div class="box" id="resultstable">);
	say qq(<h3>$cleaned position $pos</h3>);
	say qq(<p>$seq_count alleles included in analysis.</p>);
	my ( %site, %allele );

	foreach my $record (@$records) {
		my $residue = uc substr( $record->{'sequence'}, $pos - 1, 1 );
		$site{$residue}++;
		push @{ $allele{$residue} }, $record->{'id'};
	}
	my $td          = 1;
	my $scheme_list = $self->{'datastore'}->run_query(
		'SELECT id,name FROM schemes LEFT JOIN scheme_members ON '
		  . 'scheme_id=schemes.id WHERE locus=? AND scheme_id IN (SELECT scheme_id FROM scheme_fields WHERE primary_key)',
		$locus,
		{ fetch => 'all_arrayref', slice => {} }
	);
	my ( @schemes, %desc );
	foreach my $scheme (@$scheme_list) {
		push @schemes, $scheme->{'id'};
		$desc{ $scheme->{'id'} } = $scheme->{'name'};
	}
	say q(<table class="resultstable"><tr><th>Base</th><th>Number of alleles</th><th>Percentage of alleles</th>);
	say qq(<th>$desc{$_} profiles</th>) foreach @schemes;
	say q(</tr>);
	foreach my $base ( sort { $site{$b} <=> $site{$a} } ( keys(%site) ) ) {
		if ( $ENV{'MOD_PERL'} ) {
			eval { $self->{'mod_perl_request'}->rflush };
			return if $self->{'mod_perl_request'}->connection->aborted;
		}
		my @allelelist = @{ $allele{$base} };
		my @sortedalleles =
		  $locus_info->{'allele_id_format'} eq 'integer'
		  ? sort { $a <=> $b } @allelelist
		  : sort @allelelist;
		my $pc = BIGSdb::Utils::decimal_place( ( ( $site{$base} / $seq_count ) * 100 ), 2 );
		say qq(<tr class="td$td"><td>$base</td><td>$site{$base});
		if ( $site{$base} < 6 ) {
			local $" = ", $cleaned-";
			say qq(<br />($cleaned-@sortedalleles));
		}
		say qq(</td><td>$pc</td>);
		my $temp_table = $self->{'datastore'}->create_temp_list_table_from_array( 'text', \@allelelist );
		foreach my $scheme_id (@schemes) {
			my $locus_name = $self->{'datastore'}->get_scheme_warehouse_locus_name( $scheme_id, $locus );
			my $qry =
			  "SELECT COUNT(*) FROM mv_scheme_$scheme_id " . "WHERE $locus_name IN (SELECT value FROM $temp_table)";
			my $numSTs   = $self->{'datastore'}->run_query($qry);
			my $totalSTs = $self->{'datastore'}->run_query("SELECT COUNT(*) FROM mv_scheme_$scheme_id");
			print "<td>$numSTs / $totalSTs";
			my $pcST;
			if ( $totalSTs == 0 ) {
				$pcST = '-';
			} else {
				$pcST = BIGSdb::Utils::decimal_place( ( ( $numSTs / $totalSTs ) * 100 ), 2 );
			}
			say qq(<br />($pcST\%)</td>);
		}
		say q(</tr>);
		$td = $td == 1 ? 2 : 1;
	}
	say q(</table></div>);
	return;
}

sub _get_selected_alleles {
	my ( $self, $locus, $allele_ids ) = @_;
	my %selected = map { $_ => 1 } @$allele_ids;
	my $alleles  = $self->{'datastore'}->run_query( 'SELECT allele_id,sequence FROM sequences WHERE locus=?',
		$locus, { fetch => 'all_arrayref', slice => {} } );
	my @seqs;
	foreach my $allele (@$alleles) {
		next if !$selected{ $allele->{'allele_id'} };
		push @seqs, $allele->{'sequence'};
	}
	return \@seqs;
}

sub _codon {
	my ( $self, $locus, $allele_ids ) = @_;
	my $q = $self->{'cgi'};
	say q(<h1>Codon Usage</h1>);
	if ( !$self->{'config'}->{'emboss_path'} ) {
		$self->print_bad_status( { message => q(EMBOSS is not installed - function unavailable.), navbar => 1 } );
		return;
	}
	my $locus_info = $self->{'datastore'}->get_locus_info($locus);
	my $orf        = $locus_info->{'orf'} // 1;
	say q(<div class="box" id="resultspanel"><div class="scrollable">);
	my $cleaned = $self->clean_locus($locus);
	say qq(<h2>$cleaned</h2>);
	say qq(<p>ORF used: $orf</p>);
	my $seqs      = $self->_get_selected_alleles( $locus, $allele_ids );
	my $seq_count = scalar @$seqs;
	my $plural    = $seq_count != 1 ? 's' : '';
	say qq(<p>$seq_count allele$plural included in analysis.</p>);
	my $temp     = BIGSdb::Utils::get_random();
	my $tempfile = "$self->{'config'}->{secure_tmp_dir}/$temp.txt";
	my $outfile  = "$self->{'config'}->{secure_tmp_dir}/$temp.cusp";
	open( my $fh, '>', "$tempfile" ) or $logger->error("could not open temp file $tempfile");
	my $i = 1;

	foreach (@$seqs) {
		my $seq = BIGSdb::Utils::chop_seq( $_, $orf );
		say $fh ">$i\n$seq";
		$i++;
	}
	close $fh;
	system("$self->{'config'}->{'emboss_path'}/cusp -sequence $tempfile -outfile $outfile 2> /dev/null");
	unlink $tempfile;
	my @codons;
	say q(<h3>GC content</h3>);
	say q(<p>);
	open $fh, '<', $outfile || $logger->error("Can't open $outfile for reading");

	while ( my $line = <$fh> ) {
		chomp $line;
		push @codons, $line if $line && $line !~ /^\#/x;
		if ( $line =~ /%/x ) {
			$line =~ s/\#//x;
			$line =~ s/\ GC/:\ GC/x;
			say qq($line<br />);
		}
	}
	close $fh;
	say q(</p></div></div>);
	return if !$locus_info->{'coding_sequence'};
	say q(<div class="box" id="resultstable"><div class="scrollable"><h3>Codons</h3>)
	  . q[<p>Fraction: Proportion of usage of a given codon among its ]
	  . q[redundant set (i.e. the set of codons which code for this ]
	  . q[codon's amino acid).<br />]
	  . q[Frequency: Usage of given codon per 1000 codons.</p>]
	  . q[<table class="tablesorter" id="sortTable"><thead><tr><th>Codon</th>]
	  . q[<th>Amino acid</th><th>Fraction</th><th>Frequency</th><th>Number</th></tr></thead>]
	  . q[<tbody>];
	local $" = '</td><td>';
	my $td = 1;
	foreach (@codons) {
		my @values = split /\s+/x, $_;
		say qq(<tr class="td$td"><td>@values</td></tr>);
		$td = $td == 1 ? 2 : 1;
	}
	say q(</tbody></table>);
	unlink $outfile;
	say q(</div></div>);
	return;
}

sub _translate {
	my ( $self, $context ) = @_;
	say q(<h2>Translation and protein analysis</h2>);
	my $records = $self->_get_alignment_records($context);
	if ( !@$records ) {
		$self->print_bad_status( { message => q(No sequences available for translation.) } );
		return;
	}
	my $max_sequences = $self->{'config'}->{'sequence_alignment_max_sequences'} // MAX_SEQUENCES;
	if ( @$records > $max_sequences ) {
		$self->print_bad_status(
			{
				message => qq(This analysis is limited to $max_sequences allele definitions. )
				  . q(Please select fewer alleles.)
			}
		);
		return;
	}
	if ( !$self->{'config'}->{'jobs_db'} ) {
		$self->print_bad_status( { message => q(The offline sequence analysis service is not available.) } );
		return;
	}
	$self->_start_alignment(
		$context, $records,
		{
			operation         => 'translate',
			orf               => $context->{'locus_info'}->{'orf'}  // 1,
			translation_table => $self->{'system'}->{'codon_table'} // 11
		}
	);
	return;
}

sub _run_translate {
	my ( $self, $locus, $allele_ids, $options ) = @_;
	$options = {} if ref $options ne 'HASH';
	my %seqs_hash;
	my %selected = map { $_ => 1 } @$allele_ids;
	my $alleles  = $self->{'datastore'}->run_query( 'SELECT allele_id,sequence FROM sequences WHERE locus=?',
		$locus, { fetch => 'all_arrayref', slice => {} } );
	foreach my $allele (@$alleles) {
		next if !$selected{ $allele->{'allele_id'} };
		$seqs_hash{ $allele->{'allele_id'} } = $allele->{'sequence'};
	}
	my $seq_count  = keys %seqs_hash;
	my $temp       = BIGSdb::Utils::get_random();
	my $temp_file  = "$self->{'config'}->{'secure_tmp_dir'}/$temp.txt";
	my $out_file   = "$self->{'config'}->{'tmp_dir'}/$temp.pep";
	my $final_file = "$self->{'config'}->{'tmp_dir'}/$temp.aln";
	my $locus_info = $self->{'datastore'}->get_locus_info($locus);
	my $orf        = $locus_info->{'orf'} // 1;
	open( my $fh, '>', "$temp_file" ) or $logger->error("could not open temp file $temp_file");

	if ( $locus_info->{'allele_id_format'} eq 'integer' ) {
		foreach ( sort { $a <=> $b } keys %seqs_hash ) {
			say $fh ">$_\n$seqs_hash{$_}";
		}
	} else {
		foreach ( sort { $a cmp $b } keys %seqs_hash ) {
			say $fh ">$_\n$seqs_hash{$_}";
		}
	}
	close $fh;
	my %orf_frame = (
		1 => 1,
		2 => 2,
		3 => 3,
		4 => -1,
		5 => -2,
		6 => -3
	);
	system( "$self->{'config'}->{'emboss_path'}/transeq -sequence $temp_file -outseq "
		  . "$out_file -frame $orf_frame{$orf} -trim -clean 2> /dev/null" );
	if ( $seq_count > 1 ) {
		if ( $self->_does_seq_length_vary( $locus, $allele_ids ) ) {
			my $aligned_file = "$self->{'config'}->{secure_tmp_dir}/$temp.aligned";
			if ( -x $self->{'config'}->{'mafft_path'} ) {
				my $threads =
				  BIGSdb::Utils::is_int( $self->{'config'}->{'mafft_threads'} )
				  ? $self->{'config'}->{'mafft_threads'}
				  : 1;
				system( "$self->{'config'}->{'mafft_path'} --thread $threads "
					  . "--quiet --preservecase $out_file > $aligned_file" );
			} elsif ( -x $self->{'config'}->{'muscle_path'} ) {
				system( $self->{'config'}->{'muscle_path'}, '-quiet', ( -in => $out_file, -out => $aligned_file ) );
			}
			unlink $out_file;
			$out_file = $aligned_file;
		}
		my $alignwidth = $options->{'alignwidth'} // $self->{'prefs'}->{'alignwidth'} // 100;
		system( "$self->{'config'}->{'emboss_path'}/showalign -nosimilarcase -width $alignwidth "
			  . "-sequence $out_file -outfile $final_file 2> /dev/null" );
		unlink $temp_file;
	} else {
		$final_file = $out_file;
	}
	return $final_file;
}

sub get_freq_table {
	my ( $self, $freqs, $locus_info ) = @_;
	my $buffer;
	return $buffer if ref $freqs ne 'HASH';
	my $temp     = BIGSdb::Utils::get_random();
	my $filename = $self->{'config'}->{'tmp_dir'} . "/$temp.txt";
	open( my $fh, '>', $filename ) or $logger->error("Can't open output file $filename");
	my $heading = $locus_info->{'data_type'} eq 'DNA' ? 'Nucleotide' : 'Amino acid';
	$buffer .= q(<div class="box" id="resultstable">);
	$buffer .= "<h2>$heading frequencies</h2>\n";
	say $fh "$heading frequencies";
	say $fh '-' x length("$heading frequencies");
	my @chars =
	  $locus_info->{'data_type'} eq 'DNA'
	  ? qw(A C G T -)
	  : qw(G A L M F W K Q E S P V I C Y H R N D T -);
	my %standard = map { $_ => 1 } @chars;
	my %additional;

	foreach my $counts ( values %$freqs ) {
		foreach my $char ( keys %$counts ) {
			$additional{$char} = 1 if !$standard{$char};
		}
	}
	push @chars, sort keys %additional;
	my $cols = @chars * 2;
	$buffer .= q(<div class="scrollable">);
	$buffer .= q(<table class="tablesorter" id="sortTable"><thead><tr><th rowspan="2">Position</th>)
	  . qq(<th colspan="$cols" class="sorter-false">$heading</th></tr>);
	local $" = '</th><th>';
	$buffer .= qq(<tr><th>@chars</th>);
	local $" = '</th><th>%';
	$buffer .= qq(<th>\%@chars</th></tr></thead><tbody>);
	local $" = "\t";
	print $fh qq(Position\t@chars);
	local $" = "\t\%";
	say $fh qq(\t\%@chars);
	my $td = 1;

	foreach my $position ( sort { $a <=> $b } keys %$freqs ) {
		my $counts = $freqs->{$position};
		my $total  = 0;
		$total += $_ foreach values %$counts;
		$buffer .= qq(<tr class="td$td"><td>$position</td>);
		print $fh $position;
		foreach my $char (@chars) {
			my $count = $counts->{$char} // 0;
			$buffer .= qq(<td>$count</td>);
			print $fh "\t$count";
		}
		foreach my $char (@chars) {
			my $count   = $counts->{$char} // 0;
			my $percent = $total ? BIGSdb::Utils::decimal_place( 100 * $count / $total, 2 ) : 0;
			$buffer .= $percent > 0 ? qq(<td>$percent</td>) : q(<td></td>);
			print $fh $percent > 0 ? qq(\t$percent) : qq(\t);
		}
		$buffer .= qq(</tr>\n);
		print $fh qq(\n);
		$td = $td == 1 ? 2 : 1;
	}
	$buffer .= q(</tbody></table></div></div>);
	close $fh;
	$buffer .= q(<div class="box" id="resultsfooter">);
	$buffer .= q(<h2>Downloads</h2>);
	$buffer .= q(<div class="grid scrollable">);
	$buffer .= $self->get_file_output(
		{
			filename    => "$temp.txt",
			description => 'Residue frequencies'
		}
	);
	$buffer .= q(</div><div style="clear:both"></div></div>);
	return ( $buffer, "$temp.txt" );
}

sub _get_alignment_records {
	my ( $self, $context ) = @_;
	my $records = $self->_get_overview_records($context);
	return [ map { +{ id => $_->{'id'}, sequence => $_->{'sequence'} } } @$records ];
}

sub _get_alignment_digest {
	my ( $self, $context, $records, $options ) = @_;
	$options //= {};
	my $data = {
		instance  => $self->{'instance'},
		locus     => $context->{'locus'},
		data_type => $context->{'locus_info'}->{'data_type'},
		records   => $records,
		version   => 1
	};
	if ( ( $options->{'operation'} // 'align' ) eq 'translate' ) {
		$data->{'operation'}           = 'translate';
		$data->{'orf'}                 = $options->{'orf'}               // 1;
		$data->{'translation_table'}   = $options->{'translation_table'} // 11;
		$data->{'translation_version'} = 1;
	}
	my $json = JSON->new->canonical->utf8->encode($data);
	return sha256_hex($json);
}

sub requires_analysis_session {
	my ($self) = @_;
	my $function = $self->{'cgi'}->param('function') // q();
	return if $function eq 'analysisStatus';
	return if $function eq 'analysisResults';
	return if $function eq 'siteExplorer';
	return if $self->_is_inspection_function($function);
	return 1;
}

sub _store_local_alignment_resource {
	my ( $self, $context, $records ) = @_;
	my $owner = $self->get_analysis_owner;
	return if !$owner;
	my $resource_id = BIGSdb::Utils::secure_random_hex(32);
	my $resource    = {
		version   => 1,
		instance  => $self->{'instance'},
		locus     => $context->{'locus'},
		data_type => $context->{'locus_info'}->{'data_type'},
		set_id    => scalar $self->get_set_id,
		owner     => $owner,
		created   => time,
		records   => $records
	};
	my $json = encode_json($resource);
	my $path = "$self->{'config'}->{'secure_tmp_dir'}/BIGSdb_$resource_id.analysis";
	if ( !sysopen( my $fh, $path, O_WRONLY | O_CREAT | O_EXCL, 0600 ) ) {
		$logger->error("Cannot create alignment resource $path: $!");
		return;
	} else {
		binmode $fh, ':raw';
		my $written = print $fh $json;
		my $closed  = close $fh;
		if ( !$written || !$closed ) {
			$logger->error("Cannot write alignment resource $path: $!");
			unlink $path;
			return;
		}
	}
	return $resource_id;
}

sub _get_local_alignment_resource {
	my ( $self, $resource_id, $locus ) = @_;
	return if !defined $resource_id;
	return if $resource_id !~ /\A([0-9a-f]{64})\z/x;
	$resource_id = $1;
	my $path = "$self->{'config'}->{'secure_tmp_dir'}/BIGSdb_$resource_id.analysis";
	return if !-f $path;
	return if -l $path;
	my $resource;
	eval {
		my $json_ref = BIGSdb::Utils::slurp($path);
		$resource = decode_json($$json_ref);
	};
	if ($@) {
		$logger->error("Cannot read alignment resource $path: $@");
		return;
	}
	return if ref $resource ne 'HASH';
	return if ( $resource->{'version'}  // 0 ) != 1;
	return if ( $resource->{'instance'} // q() ) ne $self->{'instance'};
	return if ( $resource->{'locus'}    // q() ) ne $locus;
	my $set_id = $self->get_set_id;
	return if ( $resource->{'set_id'} // q() ) ne ( $set_id // q() );
	return if !$self->analysis_owner_matches( $resource->{'owner'} );
	return if ref $resource->{'records'} ne 'ARRAY';
	return if !@{ $resource->{'records'} };
	return $resource;
}

sub _get_alignment_resource {
	my ( $self, $options ) = @_;
	my $locus     = $options->{'locus'};
	my $operation = $options->{'operation'} // 'align';
	return if !defined $locus;
	return if $operation ne 'align' && $operation ne 'translate';
	if ( defined $options->{'job_id'} ) {
		return if defined $options->{'resource_id'};
		return $self->_get_job_alignment_resource($options);
	}
	return if $operation ne 'align';
	my $resource = $self->_get_local_alignment_resource( $options->{'resource_id'}, $locus );
	return if !$resource;
	return { %$resource, operation => 'align' };
}

sub _get_job_alignment_resource {
	my ( $self, $options ) = @_;
	my $job_id    = $options->{'job_id'};
	my $operation = $options->{'operation'} // 'align';
	return if !$self->{'jobManager'};
	my $task = $self->_get_authorised_alignment_job($job_id);
	return if !$task;
	return if $task->{'job'}->{'status'} ne 'finished';
	return if $task->{'params'}->{'locus'} ne $options->{'locus'};
	return if ( $task->{'params'}->{'operation'} // 'align' ) ne $operation;
	my $records = $self->{'jobManager'}->get_job_data( $job_id, 'alignment' );
	return if ref $records ne 'ARRAY';
	return if !@$records;
	return {
		locus     => $options->{'locus'},
		operation => $operation,
		data_type => $operation eq 'translate'
		? 'peptide'
		: $task->{'params'}->{'data_type'},
		records => $records
	};
}

sub _is_inspection_function {
	my ( $self, $function ) = @_;
	return scalar grep { $_ eq $function } qw(siteMembers proteinMembers sequenceWindow siteProfiles);
}

sub _sequence_inspection {
	my ( $self, $function ) = @_;
	my $resource = $self->_get_inspection_resource;
	if ( !$resource ) {
		say encode_json(
			{
				status  => 'unavailable',
				message => 'The alignment is unavailable or has expired.'
			}
		);
		return;
	}
	my %handlers = (
		siteMembers    => sub { $self->_get_site_members($resource) },
		proteinMembers => sub { $self->_get_protein_members($resource) },
		sequenceWindow => sub { $self->_get_sequence_window($resource) },
		siteProfiles   => sub { $self->_get_site_profiles($resource) },
	);
	my $handler  = $handlers{$function};
	my $response = $handler ? $handler->() : undef;
	$response //= {
		status  => 'invalid',
		message => 'Invalid sequence inspection request.'
	};
	say encode_json($response);
	return;
}

sub _get_inspection_resource {
	my ($self) = @_;
	my $q = $self->{'cgi'};
	return if !defined scalar $q->param('locus');
	my ( $display_loci, undef ) = $self->{'datastore'}->get_locus_list(
		{
			set_id                 => scalar $self->get_set_id,
			no_list_by_common_name => 1
		}
	);
	return if !@$display_loci;
	my $locus = $self->_get_selected_locus($display_loci);
	return if !defined $locus;
	return $self->_get_alignment_resource(
		{
			locus       => $locus,
			job_id      => scalar $q->param('job_id'),
			resource_id => scalar $q->param('resource_id'),
			operation   => scalar $q->param('operation') // 'align'
		}
	);
}

sub _get_inspection_pagination {
	my ( $self, $default_limit, $max_limit ) = @_;
	my $q      = $self->{'cgi'};
	my $offset = $q->param('offset') // 0;
	my $limit  = $q->param('limit')  // $default_limit;
	return if !BIGSdb::Utils::is_int($offset);
	return if !BIGSdb::Utils::is_int($limit);
	return if $offset < 0;
	return if $limit < 1 || $limit > $max_limit;
	return {
		offset => 0 + $offset,
		limit  => 0 + $limit
	};
}

sub _paginate_inspection_records {
	my ( $self, $records, $pagination ) = @_;
	my $offset = $pagination->{'offset'};
	my $limit  = $pagination->{'limit'};
	my $total  = scalar @$records;
	return [] if $offset >= $total;
	my $end = $offset + $limit - 1;
	$end = $total - 1 if $end >= $total;
	return [ @$records[ $offset .. $end ] ];
}

sub _get_inspection_site {
	my ( $self, $resource ) = @_;
	my $q       = $self->{'cgi'};
	my $pos     = $q->param('pos');
	my $residue = $q->param('residue');
	return if !defined $pos;
	return if !BIGSdb::Utils::is_int($pos);
	return if $pos < 1;
	my $length = length $resource->{'records'}->[0]->{'sequence'};
	return if $pos > $length;
	return if !defined $residue;
	return if $residue !~ /\A[A-Za-z*-]\z/x;
	return {
		position => 0 + $pos,
		residue  => uc $residue
	};
}

sub _get_inspection_window {
	my ( $self, $resource ) = @_;
	my $q     = $self->{'cgi'};
	my $start = $q->param('start') // 1;
	my $width = $q->param('width') // DEFAULT_SEQUENCE_WIDTH;
	return if !BIGSdb::Utils::is_int($start);
	return if !BIGSdb::Utils::is_int($width);
	return if $start < 1;
	return if $width < 1 || $width > MAX_SEQUENCE_WIDTH;
	my $length = length $resource->{'records'}->[0]->{'sequence'};
	return if $start > $length;
	my $end = $start + $width - 1;
	$end = $length if $end > $length;
	return {
		start            => 0 + $start,
		end              => $end,
		width            => $end - $start + 1,
		alignment_length => $length
	};
}

sub _get_inspection_window_records {
	my ( $self, $resource ) = @_;
	my $q       = $self->{'cgi'};
	my $pos     = $q->param('pos');
	my $residue = $q->param('residue');
	if ( !defined $pos && !defined $residue ) {
		return $resource->{'records'};
	}
	my $site = $self->_get_inspection_site($resource);
	return if !$site;
	return $self->_get_records_at_site( $resource->{'records'}, $site );
}

sub _get_sequence_window {
	my ( $self, $resource ) = @_;
	my $window = $self->_get_inspection_window($resource);
	return if !$window;
	my $pagination = $self->_get_inspection_pagination( DEFAULT_SEQUENCE_ROWS, MAX_SEQUENCE_ROWS );
	return if !$pagination;
	my $records = $self->_get_inspection_window_records($resource);
	return if !defined $records;
	my $page = $self->_paginate_inspection_records( $records, $pagination );
	my @fragments;

	foreach my $record (@$page) {
		my $fragment = {
			id       => "$record->{'id'}",
			sequence => substr( $record->{'sequence'}, $window->{'start'} - 1, $window->{'width'} )
		};
		if ( $resource->{'operation'} eq 'translate' ) {
			$fragment->{'allele_count'} =
			  scalar @{ $record->{'allele_ids'} };
		}
		push @fragments, $fragment;
	}
	return {
		status        => 'ok',
		operation     => $resource->{'operation'},
		data_type     => $resource->{'data_type'},
		total_records => scalar @$records,
		%$window,
		%$pagination,
		records => \@fragments
	};
}

sub _get_records_at_site {
	my ( $self, $records, $site ) = @_;
	my $offset   = $site->{'position'} - 1;
	my $residue  = $site->{'residue'};
	my @matching = grep { uc substr( $_->{'sequence'}, $offset, 1 ) eq $residue } @$records;
	return \@matching;
}

sub _get_site_members {
	my ( $self, $resource ) = @_;
	my $site = $self->_get_inspection_site($resource);
	return if !$site;
	my $pagination = $self->_get_inspection_pagination( DEFAULT_INSPECTION_LIMIT, MAX_INSPECTION_LIMIT );
	return if !$pagination;
	my $matching = $self->_get_records_at_site( $resource->{'records'}, $site );
	my $response = {
		status    => 'ok',
		operation => $resource->{'operation'},
		position  => $site->{'position'},
		residue   => $site->{'residue'},
		total     => scalar @$matching,
		%$pagination
	};
	if ( $resource->{'operation'} eq 'translate' ) {
		$self->_add_protein_site_members( $response, $matching, $pagination );
		return $response;
	}
	$self->_add_allele_site_members( $response, $resource, $matching, $pagination );
	return $response;
}

sub _add_allele_site_members {
	my ( $self, $response, $resource, $matching, $pagination ) = @_;
	my $locus_info =
	  $self->{'datastore'}->get_locus_info( $resource->{'locus'} );
	my @ids = map { "$_->{'id'}" } @$matching;
	@ids =
	  $locus_info->{'allele_id_format'} eq 'integer'
	  ? sort { $a <=> $b } @ids
	  : sort @ids;
	$response->{'allele_count'} = scalar @ids;
	$response->{'allele_ids'}   = $self->_paginate_inspection_records( \@ids, $pagination );
	return;
}

sub _add_protein_site_members {
	my ( $self, $response, $matching, $pagination ) = @_;
	my $allele_count = 0;
	foreach my $record (@$matching) {
		$allele_count += scalar @{ $record->{'allele_ids'} };
	}
	my $page = $self->_paginate_inspection_records( $matching, $pagination );
	$response->{'protein_count'} = scalar @$matching;
	$response->{'allele_count'}  = $allele_count;
	$response->{'groups'} = [ map { +{ id => $_->{'id'}, allele_count => scalar @{ $_->{'allele_ids'} } } } @$page ];
	return;
}

sub _get_protein_members {
	my ( $self, $resource ) = @_;
	return if $resource->{'operation'} ne 'translate';
	my $group_id = $self->{'cgi'}->param('group_id');
	return if !defined $group_id;
	return if $group_id !~ /\Aprotein_[1-9][0-9]*\z/x;
	my $pagination = $self->_get_inspection_pagination( DEFAULT_INSPECTION_LIMIT, MAX_INSPECTION_LIMIT );
	return if !$pagination;
	my ($group) = grep { $_->{'id'} eq $group_id } @{ $resource->{'records'} };
	return if !$group;
	my $locus_info =
	  $self->{'datastore'}->get_locus_info( $resource->{'locus'} );
	my @ids = map { "$_" } @{ $group->{'allele_ids'} };
	@ids =
	  $locus_info->{'allele_id_format'} eq 'integer'
	  ? sort { $a <=> $b } @ids
	  : sort @ids;
	return {
		status       => 'ok',
		group_id     => $group_id,
		total        => scalar @ids,
		allele_count => scalar @ids,
		%$pagination,
		allele_ids => $self->_paginate_inspection_records( \@ids, $pagination )
	};
}
1;
