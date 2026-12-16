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
  get_codon_usage
);
use BIGSdb::IsolateSequenceDataset;
use BIGSdb::SequenceDataset qw(get_dataset_isolate_ids get_sequence_allele_index);
use BIGSdb::Utils;
use BIGSdb::Constants qw(TEXT_FILE);
use Digest::SHA       qw(sha256_hex);
use JSON              qw(encode_json decode_json);
use Time::Local       qw(timegm);
use Log::Log4perl     qw(get_logger);
use Fcntl             qw(O_WRONLY O_CREAT O_EXCL);
use List::Util        qw(any);
my $logger = get_logger('BIGSdb.Plugins');
use Bio::SeqIO;
use constant MAX_SEQUENCES                 => 5000;
use constant MAX_DISPLAY_PROTEIN_GROUPS    => 100;
use constant DEFAULT_INSPECTION_LIMIT      => 50;
use constant MAX_INSPECTION_LIMIT          => 200;
use constant MAX_SEQUENCE_SELECTION_IDS    => 1000;
use constant MAX_SEQUENCE_SELECTION_LENGTH => 65_536;
use constant DEFAULT_SEQUENCE_ROWS         => 25;
use constant MAX_SEQUENCE_ROWS             => 100;
use constant DEFAULT_SEQUENCE_WIDTH        => 50;
use constant MAX_SEQUENCE_WIDTH            => 200;
use constant STYLESHEET                    => 'https://pubmlst.org/css/bigsdb.min.css';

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
		buttontext => 'Locus Explorer',
		module     => 'LocusExplorer',
		url        => "$self->{'config'}->{'doclink'}/data_analysis/locus_explorer.html",
		version    => '2.0.0',
		dbtype     => 'sequences,isolates',
		seqdb_type => 'sequences',
		input      => 'query',
		section    => 'postquery,analysis',
		requires   => 'SequenceAlignment,SequenceAcquisition',
		image      => '/images/plugins/LocusExplorer/screenshot.png',
		order      => 50
	);
	return \%att;
}

sub _get_isolate_export_spec {
	my ( $self, $type ) = @_;
	return if !defined $type;
	my %specs = (
		alleles => {
			filename => 'alleles.fasta',
			label    => 'Distinct allele sequences',
			resource => 'acquisition'
		},
		allele_alignment => {
			filename => 'allele_alignment.fasta',
			label    => 'Aligned allele sequences',
			resource => 'align'
		},
		allele_membership => {
			filename   => 'allele_membership.tsv',
			label      => 'Allele-isolate membership',
			resource   => 'acquisition',
			membership => 1
		},
		proteins => {
			filename => 'proteins.fasta',
			label    => 'Distinct protein sequences',
			resource => 'translate'
		},
		protein_alignment => {
			filename  => 'protein_alignment.fasta',
			label     => 'Aligned protein sequences',
			resource  => 'translate',
			alignment => 1
		},
		protein_membership => {
			filename   => 'protein_membership.tsv',
			label      => 'Protein-allele-isolate membership',
			resource   => 'translate',
			membership => 1
		}
	);
	return $specs{$type};
}

sub get_initiation_values {
	my ($self) = @_;
	my $function = $self->{'cgi'}->param('function') // q();
	if ( $function eq 'sequenceDownload' ) {
		my $spec     = $self->_get_isolate_export_spec( scalar $self->{'cgi'}->param('export') );
		my $job_id   = $self->{'cgi'}->param('job_id');
		my $filename = 'locus_explorer.txt';
		if ( $spec && defined $job_id && $job_id =~ /\ABIGSdb_[0-9_]+\z/x ) {
			$filename = "${job_id}_$spec->{'filename'}";
		}
		return {
			type       => 'text',
			attachment => $filename,
			noCache    => 1,
			noStore    => 1
		};
	}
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
		pluginCSS          => 'LocusExplorer.min.css',
		noCache            => 1,
		allowExpand        => 1
	};
}
sub requires_guid { return 1 }

sub get_plugin_javascript {
	my ($self) = @_;
	my $buffer = <<'END';

$(function () {
	var $initialForm = $('#locus_explorer_initial_form');

	if ($initialForm.length) {
		$('#locus_explorer_start').hide();
		$initialForm.find('#locus').select2({
			width: '100%',
			dropdownAutoWidth: true
		}).on('change', function () {
			if ($(this).val()) {
				$('#locus_explorer_start').trigger('click');
			}
		});
	}
	var $form = $('#locus_explorer_form');
	if ($form.length) {
		$('#locus').select2({
			width: '100%',
			dropdownAutoWidth: true
		});

		var isolateDatabase =
			$('#le_database_type').val() === 'isolates';

		var $ids = $form.find('.le_selection_ids');

		var initialSelection = $('#selection').val();
		var initialIds = $ids.val();

		function update_selection() {
			var custom = $('#selection').val() === 'custom';
		
			var changed =
				$('#selection').val() !== initialSelection ||
				(custom && $ids.val() !== initialIds);
		
			$('#custom_allele_selection').toggle(custom);
			$('#locus_explorer_apply').toggle(changed);
		}

		$('#selection').on('change', update_selection);

		$ids.on('input', update_selection);

		update_selection();

		$('#locus').on('change', function () {
			if (!isolateDatabase) {
				$('#selection').val('all');
				$ids.val('');
				$('#query_file,#list_file,#selection_locus').val('');
			}

			$('#locus_explorer_apply').trigger('click');
		});
		$('#weighting').on('change', function () {
			$form.find('button[name="analysis"][aria-current="page"]')
				.trigger('click');
		});
	}
	BIGSdbLocusExplorer.initialise();
	function initialise_analysis_polling() {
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
		var parameters = {
			db: instance,
			page: 'plugin',
			name: 'LocusExplorer',
			function: action,
			job_id: jobId
		};
	
		if ($('#weighting').length) {
			parameters.weighting = $('#weighting').val();
		}
	
		var analysis = $('#locus_explorer_form')
			.find('button[name="analysis"][aria-current="page"]')
			.val();
	
		if (analysis) {
			parameters.analysis = analysis;
		}
	
		return parameters;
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
			$(window).off('pagehide.leAnalysisPolling');
		
			$results.replaceWith(html);
			$('table.tablesorter').tablesorter();
			BIGSdbLocusExplorer.initialise();
		
			initialise_analysis_polling();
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
						Number(data.jobs_ahead).toLocaleString() + ' job(s) ahead.';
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
					data.message || 'The analysis task is unavailable.',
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

	$(window).off('pagehide.leAnalysisPolling')
	.on('pagehide.leAnalysisPolling', function () {
		stop_polling();

		if (request) {
			request.abort();
		}
	});

	schedule_poll();
	}
		
	initialise_analysis_polling();
});
END
	return $buffer;
}

sub _get_sequence_selection_ids {
	my ( $self, $list ) = @_;
	return if !defined $list;
	return if length $list > MAX_SEQUENCE_SELECTION_LENGTH;
	my %ids;
	foreach my $id ( split /\s+/x, $list ) {
		next if $id eq q();
		$ids{$id} = 1;
	}
	return if !keys %ids;
	return if keys %ids > MAX_SEQUENCE_SELECTION_IDS;
	return \%ids;
}

sub _get_allele_info_link {
	my ( $self, $locus, $allele_id ) = @_;
	my $label = CGI::escapeHTML($allele_id);
	return $label if $self->{'system'}->{'dbtype'} ne 'sequences';
	my $db            = CGI::escape( $self->{'instance'} );
	my $encoded_locus = CGI::escape($locus);
	my $encoded_id    = CGI::escape($allele_id);
	my $url =
	  "$self->{'system'}->{'script_name'}?db=$db&page=alleleInfo" . "&locus=$encoded_locus&allele_id=$encoded_id";
	$url = CGI::escapeHTML($url);
	return qq(<a href="$url" target="_blank" rel="noopener noreferrer">$label</a>);
}

sub _get_isolate_selected_sequence_records {
	my ( $self, $resource, $mode, $ids ) = @_;
	if ( $mode ne 'alleles' ) {
		my @matching = grep { $ids->{ $_->{'id'} } } @{ $resource->{'records'} };
		my %missing  = %$ids;
		delete $missing{ $_->{'id'} } foreach @matching;
		return {
			records     => \@matching,
			missing_ids => [ sort keys %missing ]
		};
	}
	my $index = $self->_get_isolate_sequence_allele_index($resource);
	return if !$index;
	my @matching;
	my %missing = %$ids;
	foreach my $record ( @{ $resource->{'records'} } ) {
		my $sequence_ids = $self->_get_membership_sequence_ids( $record, $resource->{'operation'} );
		return if !$sequence_ids;
		my $matched = 0;
		foreach my $sequence_id (@$sequence_ids) {
			my $allele_ids = $self->_get_indexed_allele_ids( $index, $sequence_id );
			return if !$allele_ids;
			foreach my $allele_id (@$allele_ids) {
				if ( $ids->{$allele_id} ) {
					$matched = 1;
					delete $missing{$allele_id};
				}
			}
		}
		push @matching, $record if $matched;
	}
	return {
		records      => \@matching,
		missing_ids  => [ sort keys %missing ],
		allele_index => $index
	};
}

sub _get_isolate_window_selection {
	my ( $self, $resource ) = @_;
	my $q       = $self->{'cgi'};
	my $mode    = $q->param('selection_mode');
	my $list    = $q->param('sequence_ids');
	my $pos     = $q->param('pos');
	my $residue = $q->param('residue');
	if ( defined $mode || defined $list ) {
		return if defined $pos || defined $residue;
		return if !defined $mode;
		my %allowed = (
			alleles  => 1,
			proteins => $resource->{'operation'} eq 'translate'
		);
		return if !$allowed{$mode};
		my $ids = $self->_get_sequence_selection_ids($list);
		return if !$ids;
		return $self->_get_isolate_selected_sequence_records( $resource, $mode, $ids );
	}
	my $records = $self->_get_inspection_window_records($resource);
	return if !defined $records;
	return { records => $records };
}

sub _get_selected_sequence_records {
	my ( $self, $resource, $mode, $ids ) = @_;
	my @matching;
	foreach my $record ( @{ $resource->{'records'} } ) {
		if ( $mode eq 'alleles' && $resource->{'operation'} eq 'translate' ) {
			my $match = any { $ids->{$_} } @{ $record->{'allele_ids'} };
			push @matching, $record if $match;
		} else {
			push @matching, $record if $ids->{ $record->{'id'} };
		}
	}
	return \@matching;
}

sub _get_defined_allele_records {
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

sub _get_sequence_records {
	my ( $self, $context ) = @_;
	if ( $context->{'dataset'} ) {
		return $context->{'dataset'}->{'records'};
	}
	return $self->_get_defined_allele_records($context);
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

sub _is_isolate_database {
	my ($self) = @_;
	return ( $self->{'system'}->{'dbtype'} // q() ) eq 'isolates';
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
	if ( $function eq 'sequenceDownload' ) {
		$self->_sequence_download;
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
	my $requested_locus = $q->param('locus');
	if ( !defined $requested_locus || !length $requested_locus ) {
		if ( $function eq 'siteExplorer' ) {
			$self->print_bad_status( { message => q(No locus selected.), navbar => 1 } );
			return;
		}
		say q(<p class="le_intro">Explore sequence diversity, molecular characteristics )
		  . q(and functional variation at individual loci.</p>);
		$self->_print_initial_locus_selection( $display_loci, $cleaned );
		$self->_print_initial_features;
		return;
	}
	my $locus = $self->_get_selected_locus($display_loci);
	if ( !defined $locus ) {
		$self->print_bad_status( { message => q(Invalid locus selected.), navbar => 1 } );
		return;
	}
	if ( $function eq 'siteExplorer' ) {
		if ( $self->_is_isolate_database ) {
			$self->print_bad_status(
				{ message => q(Standalone Site Explorer is not available for isolate datasets.) } );
			return;
		}
		$self->_site_explorer($locus);
		return;
	}
	my $locus_info = $self->{'datastore'}->get_locus_info($locus);
	return if !$locus_info;
	my $context = {
		locus        => $locus,
		locus_info   => $locus_info,
		display_loci => $display_loci,
		cleaned      => $cleaned
	};
	if ( $self->_is_isolate_database ) {
		$self->_run_isolate_analysis($context);
	} else {
		$self->_run_allele_analysis($context);
	}
	return;
}

sub _run_allele_analysis {
	my ( $self, $context ) = @_;
	my $locus      = $context->{'locus'};
	my $locus_info = $context->{'locus_info'};
	my $available  = $self->_get_available_alleles( $locus, $locus_info );
	my $selection  = $self->_resolve_allele_selection( $locus, $available );
	my $analyses   = $self->_get_available_analyses( $locus, $locus_info, $selection->{'allele_ids'} );
	$context->{'available'} = $available;
	$context->{'selection'} = $selection;
	$context->{'analyses'}  = $analyses;
	$context->{'analysis'}  = $self->_get_requested_analysis($analyses);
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

sub _get_requested_analysis {
	my ( $self, $analyses ) = @_;
	my $q = $self->{'cgi'};
	return 'overview' if $q->param('apply_selection');
	return 'overview' if $q->param('refresh_dataset');
	my $analysis = $q->param('analysis') // 'overview';
	return $analysis if grep { $_ eq $analysis } @$analyses;
	return 'overview';
}

sub _get_available_isolate_count {
	my ($self) = @_;
	my $view = $self->{'system'}->{'view'};
	return $self->{'datastore'}->run_query("SELECT COUNT(DISTINCT id) FROM $view");
}

sub _get_current_isolates {
	my ($self) = @_;
	my $view = $self->{'system'}->{'view'};
	return $self->{'datastore'}->run_query( "SELECT DISTINCT id FROM $view WHERE new_version IS NULL ORDER BY id",
		undef, { fetch => 'col_arrayref' } );
}

sub _resolve_isolate_selection {
	my ($self)     = @_;
	my $q          = $self->{'cgi'};
	my $query_file = $q->param('query_file');
	my $list_file  = $q->param('list_file');
	my $paste_list = $q->param('isolate_paste_list') // q();
	my $mode       = $q->param('selection');
	$mode //= $query_file ? 'query' : 'all';
	my $selection = {
		mode        => $mode,
		query_file  => $query_file,
		list_file   => $list_file,
		paste_list  => $paste_list,
		isolate_ids => []
	};

	if ( $mode eq 'all' ) {
		$selection->{'isolate_ids'} = $self->_get_current_isolates;
		return $selection;
	}
	my $requested = $self->_get_requested_isolate_ids($selection);
	if ( !defined $requested ) {
		$selection->{'error'} = q(The isolate selection could not be retrieved.);
		return $selection;
	}
	my $provider  = $self->_get_isolate_dataset_provider;
	my $validated = $provider->validate_isolate_ids($requested);
	if ( @{ $validated->{'invalid'} } ) {
		$selection->{'error'} = q(One or more selected isolate identifiers are invalid or unavailable.);
		return $selection;
	}
	$selection->{'isolate_ids'} = $validated->{'valid'};
	return $selection;
}

sub _get_requested_isolate_ids {
	my ( $self, $selection ) = @_;
	my $mode = $selection->{'mode'};
	if ( $mode eq 'custom' ) {
		my @ids = split /\s+/x, $selection->{'paste_list'};
		return \@ids;
	}
	if ( $mode eq 'query' ) {
		return if !$selection->{'query_file'};
		my $qry_ref = $self->get_query( $selection->{'query_file'} );
		return if !$qry_ref;
		return $self->get_ids_from_query($qry_ref);
	}
	return;
}

sub _get_available_isolate_analyses {
	my ( $self, $context ) = @_;
	my @analyses = ('overview');
	return \@analyses if !$self->{'config'}->{'jobs_db'};
	my $aligner_available = $self->{'config'}->{'muscle_path'}
	  || $self->{'config'}->{'mafft_path'};
	push @analyses, 'snp' if $aligner_available;
	my $locus_info = $context->{'locus_info'};
	if (   $locus_info->{'data_type'} eq 'DNA'
		&& $locus_info->{'coding_sequence'} )
	{
		push @analyses, 'codon';
		push @analyses, 'translate';
	}
	return \@analyses;
}

sub _run_isolate_analysis {
	my ( $self, $context ) = @_;
	my $selection = $self->_resolve_isolate_selection;
	$context->{'selection'} = $selection;
	my $analyses = $self->_get_available_isolate_analyses($context);
	$context->{'analyses'} = $analyses;
	$context->{'analysis'} = $self->_get_requested_analysis($analyses);
	$self->_print_interface($context);
	if ( $selection->{'error'} ) {
		$self->print_bad_status( { message => $selection->{'error'} } );
		return;
	}
	if ( !@{ $selection->{'isolate_ids'} } ) {
		$self->print_bad_status( { message => q(No isolates selected for analysis.) } );
		return;
	}
	$self->_start_acquisition($context);
	return;
}

sub _get_selected_locus {
	my ( $self, $display_loci ) = @_;
	my $q         = $self->{'cgi'};
	my $requested = $q->param('locus');
	return if !defined $requested || !length $requested;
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

sub _print_analysis_navigation {
	my ( $self, $context ) = @_;
	my $labels = {
		overview  => 'Overview',
		snp       => 'Variation',
		codon     => 'Codon usage',
		translate => 'Translation'
	};
	my $icons = {
		overview  => 'fa-chart-pie',
		snp       => 'fa-chart-line',
		codon     => 'fa-chart-bar',
		translate => 'fa-dna'
	};
	say q(<nav aria-label="Locus Explorer analyses">);
	say q(<div class="locus_explorer_navigation">);
	foreach my $analysis ( @{ $context->{'analyses'} } ) {
		my $current = $analysis eq $context->{'analysis'};
		my $class   = $current ? 'locus_explorer_tab locus_explorer_active' : 'locus_explorer_tab';
		my $aria    = $current ? ' aria-current="page"'                     : q();
		say qq(<button type="submit" name="analysis" value="$analysis" )
		  . qq(class="$class"$aria>)
		  . qq(<span class="fas $icons->{$analysis}" aria-hidden="true"></span>)
		  . qq(<span>$labels->{$analysis}</span></button>);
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
	my $records = $self->_get_sequence_records($context);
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
	my $dna  = $context->{'locus_info'}->{'data_type'} eq 'DNA';
	my $unit = $dna ? 'bp' : 'aa';
	my @summary;
	if ( $context->{'dataset'} ) {
		my $label =
		  $context->{'weighting'} eq 'distinct_sequences'
		  ? 'Distinct sequences analysed'
		  : 'Allele occurrences analysed';
		push @summary, [ $label, $stats->{'sequence_count'} ];
	} else {
		push @summary, [ 'Selected alleles', $stats->{'record_count'} ];
	}
	push @summary, [ 'Sequence type', $dna ? 'DNA' : 'Peptide' ];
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
			[ $context->{'dataset'} ? 'Mean sequence GC content' : 'Mean allele GC content', 'mean_gc_proportion' ],
			[
				$context->{'dataset'} ? 'Median sequence GC content' : 'Median allele GC content',
				'median_gc_proportion'
			],
			[ 'Minimum GC content',   'min_gc_proportion' ],
			[ 'Maximum GC content',   'max_gc_proportion' ],
			[ 'Aggregate GC content', 'gc_proportion' ]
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
		my $gc_label = 'Alleles with calculable GC content';
		if ( $context->{'dataset'} ) {
			$gc_label =
			  $context->{'weighting'} eq 'distinct_sequences'
			  ? 'Distinct sequences with calculable GC content'
			  : 'Allele occurrences with calculable GC content';
		}
		push @summary, [ $gc_label, $stats->{'gc_sequence_count'} ];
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
	$self->_print_metrics($summary);
	return;
}

sub _print_isolate_protein_characteristics {
	my ( $self, $locus, $groups, $weighting ) = @_;
	my $records = $self->_get_weighted_protein_records( $groups, $weighting );
	return if !@$records;
	my $stats  = get_sequence_stats( $records, { data_type => 'peptide' } );
	my $label  = $self->_get_isolate_weighting_label( $weighting, { translation => 1 } );
	my $mean   = BIGSdb::Utils::decimal_place( $stats->{'mean_length'}, 2 );
	my $median = $stats->{'median_length'};
	say q(<div class="box" id="isolate_protein_characteristics">);
	say q(<h3>Protein characteristics</h3>);
	say qq(<p class="comment">Weighting: $label.</p>);
	$self->_print_metrics(
		[
			[ "$label analysed",        $stats->{'sequence_count'} ],
			[ 'Minimum protein length', "$stats->{'min_length'} aa" ],
			[ 'Maximum protein length', "$stats->{'max_length'} aa" ],
			[ 'Mean protein length',    "$mean aa" ],
			[ 'Median protein length',  "$median aa" ]
		]
	);
	say q(</div>);
	my $context = {
		locus       => $locus,
		locus_info  => { data_type => 'peptide' },
		dataset     => 1,
		weighting   => $weighting,
		translation => 1
	};
	my $charts = $self->_get_overview_chart_data( $context, $records, $stats );
	$self->_print_overview_charts($charts);
	return;
}

sub _format_metric_value {
	my ( $self, $value ) = @_;
	return '-' if !defined $value;
	if ( $value =~ /\A([+-]?[0-9]+)(\.[0-9]+)?(%|\x20bp|\x20aa)?\z/x ) {
		my ( $integer, $fraction, $suffix ) = ( $1, $2, $3 );
		return BIGSdb::Utils::commify($integer) . ( $fraction // q() ) . ( $suffix // q() );
	}
	return $value;
}

sub _print_metrics {
	my ( $self, $metrics ) = @_;
	say q(<div class="locus_explorer_metrics">);
	foreach my $metric (@$metrics) {
		my ( $label, $value ) = @$metric;
		$label = CGI::escapeHTML($label);
		$value = CGI::escapeHTML( $self->_format_metric_value($value) );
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
	my $count_label = 'Alleles';
	if ( $context->{'dataset'} ) {
		$count_label =
		  $self->_get_isolate_weighting_label( $context->{'weighting'}, { translation => $context->{'translation'} } );
	}
	if ( $stats->{'min_length'} != $stats->{'max_length'} ) {
		my $unit =
		  $context->{'locus_info'}->{'data_type'} eq 'DNA'
		  ? 'bp'
		  : 'aa';
		push @charts,
		  {
			id        => 'locus_length_chart',
			title     => 'Sequence length distribution',
			'x_label' => "Sequence length ($unit)",
			'y_label' => $count_label,
			type      => 'bar',
			data      => get_length_histogram( $stats->{'length_counts'} )
		  };
	}
	if ( $stats->{'gc_sequence_count'} ) {
		push @charts,
		  {
			id        => 'locus_gc_chart',
			title     => 'GC content distribution',
			'x_label' => 'GC content (%)',
			'y_label' => $count_label,
			type      => 'bar',
			data      => $self->_get_gc_histogram($stats)
		  };
	}
	if ( $stats->{'valid_count'} ) {
		my $chart = {
			id        => 'locus_composition_chart',
			title     => 'Residue composition',
			'x_label' => 'Residue',
			'y_label' => 'Proportion (%)',
			type      => 'bar',
			data      => $self->_get_composition_data( $context, $stats )
		};
		$chart->{'property_colouring'} = 1
		  if $context->{'locus_info'}->{'data_type'} eq 'peptide';
		push @charts, $chart;
	}
	my $growth =
	  $context->{'dataset'}
	  ? []
	  : $self->_get_registration_data($records);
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

sub _print_isolate_dataset_summary {
	my ( $self, $dataset ) = @_;
	my $counts = $dataset->{'counts'};
	say q(<div class="box" id="isolate_dataset_summary">);
	say q(<h2>Sequence acquisition summary</h2>);
	$self->_print_metrics(
		[
			[ 'Selected isolates',    $dataset->{'selected_isolate_count'} ],
			[ 'Isolates represented', $counts->{'isolate_count'} ],
			[ 'Isolates excluded',    $dataset->{'excluded_isolate_count'} ],
			[ 'Allele occurrences',   $counts->{'sequence_occurrences'} ],
			[ 'Distinct sequences',   $counts->{'distinct_sequences'} ]
		]
	);
	say q(<p class="comment">Only isolates with eligible designated allele sequences )
	  . q(contribute to the analysis. An isolate may contribute more than one )
	  . q(distinct allele designation.</p>);
	say q(</div>);
	return;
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

sub _get_acquisition_submission {
	my ( $self, $context ) = @_;
	my $owner = $self->get_analysis_owner;
	return if !$owner;
	my $ids    = $context->{'selection'}->{'isolate_ids'};
	my $params = {
		locus            => $context->{'locus'},
		data_type        => $context->{'locus_info'}->{'data_type'},
		dataset_type     => 'isolate_sequences',
		dataset_version  => 2,
		selection_digest => sha256_hex( join ',', @$ids ),
		owner_type       => $owner->{'type'}
	};
	$params->{'owner_digest'} = $owner->{'digest'}
	  if $owner->{'type'} eq 'session';
	my $set_id = $self->get_set_id;
	$params->{'set_id'} = $set_id if defined $set_id;
	return {
		dbase_config => $self->{'instance'},
		ip_address   => $self->{'cgi'}->remote_host,
		module       => 'SequenceAcquisition',
		username     => $self->{'username'},
		no_progress  => 1,
		parameters   => $params,
		data         => {
			isolate_ids => $ids
		}
	};
}

sub _start_acquisition {
	my ( $self, $context ) = @_;
	my $submission = $self->_get_acquisition_submission($context);
	if ( !$submission ) {
		$self->print_bad_status( { message => q(A browser session is required for this analysis.) } );
		return;
	}
	my $manager = $self->{'jobManager'};
	my $count   = scalar @{ $submission->{'data'}->{'isolate_ids'} };
	my $options = { refresh => $self->{'cgi'}->param('refresh_dataset') ? 1 : 0 };
	return if $self->_reuse_acquisition( $submission, $count, $options );
	my $job_id = $manager->add_job($submission);
	if ( !defined $job_id ) {
		$self->print_bad_status(
			{ message => q(The sequence acquisition could not be submitted. Please try again later.) } );
		return;
	}
	my $job = $manager->get_job($job_id);
	if ( !$job ) {
		$self->print_bad_status( { message => q(The sequence acquisition task is unavailable.) } );
		return;
	}
	if ( $job->{'status'} =~ /\Arejected\s+-\s+duplicate\s+job/x ) {
		return if $self->_reuse_acquisition( $submission, $count, $options );
	}
	if ( $job->{'status'} =~ /\Arejected/x ) {
		$self->print_bad_status(
			{ message => q(The sequence acquisition request was rejected. A job limit may have been reached.) } );
		return;
	}
	$self->_print_alignment_wait( $job_id, $count, { acquisition => 1 } );
	return;
}

sub _reuse_acquisition {
	my ( $self, $submission, $count, $options ) = @_;
	$options //= {};
	my $manager = $self->{'jobManager'};
	my $job_ids = $manager->find_reusable_jobs($submission);
	foreach my $job_id ( @{ $job_ids // [] } ) {
		my $task = $self->_get_authorised_acquisition_job($job_id);
		next if !$task;
		next if !$self->_acquisition_parameters_match( $task->{'params'}, $submission->{'parameters'} );
		my $status = $task->{'job'}->{'status'};
		if ( $status eq 'finished' ) {
			next     if $options->{'refresh'};
			return 1 if $self->_print_completed_acquisition( $job_id, $task, { reused => 1 } );
			next;
		}
		if ( $status eq 'submitted' || $status eq 'started' ) {
			$self->_print_alignment_wait( $job_id, $count, { acquisition => 1 } );
			return 1;
		}
	}
	return;
}

sub _acquisition_parameters_match {
	my ( $self, $stored, $requested ) = @_;
	foreach my $key (
		qw(locus data_type dataset_type dataset_version
		selection_digest owner_type owner_digest set_id)
	  )
	{
		return 0 if ( $stored->{$key} // q() ) ne ( $requested->{$key} // q() );
	}
	return 1;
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
	if ( $context->{'dataset'} ) {
		$params->{'dataset_type'}       = 'isolate_sequences';
		$params->{'dataset_version'}    = 2;
		$params->{'acquisition_job_id'} = $context->{'dataset'}->{'job_id'}
		  if defined $context->{'dataset'}->{'job_id'};
	}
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
	$submission->{'data'} = $self->_get_alignment_submission_data( $context, $records );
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
	$self->_print_alignment_wait(
		$job_id, $count,
		{
			isolate_alignment => $context->{'dataset'} ? 1 : 0
		}
	);
	return;
}

sub _get_alignment_submission_data {
	my ( $self, $context, $records ) = @_;
	my $data = { input => $records };
	if ( $context->{'dataset'} ) {
		my $dataset = $context->{'dataset'};
		$data->{'dataset_metadata'} = $self->_get_dataset_metadata($dataset);
		if ( !defined $dataset->{'job_id'} ) {
			$data->{'membership'} = $dataset->{'membership'};
		}
	}
	return $data;
}

sub _get_authorised_sequence_job {
	my ( $self, $job_id, $module ) = @_;
	return if !defined $job_id;
	return if $job_id !~ /\ABIGSdb_[0-9_]+\z/x;
	my $manager = $self->{'jobManager'};
	my $job     = $manager->get_job($job_id);
	return if !$job;
	return if $job->{'module'} ne $module;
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

sub _get_authorised_alignment_job {
	my ( $self, $job_id, $options ) = @_;
	$options //= {};
	my $task = $self->_get_authorised_sequence_job( $job_id, 'SequenceAlignment' );
	return if !$task;
	if ( ( $task->{'params'}->{'dataset_type'} // q() ) eq 'isolate_sequences' ) {
		return if ( $task->{'params'}->{'dataset_version'} // q() ) ne '2';
		return if !$self->_is_isolate_database;
		my $acquisition_id = $task->{'params'}->{'acquisition_job_id'};
		if ( defined $acquisition_id ) {
			my $acquisition = $self->_get_authorised_acquisition_job($acquisition_id);
			return if !$acquisition;
			return if $acquisition->{'job'}->{'status'} ne 'finished';
			foreach my $key (qw(locus data_type)) {
				return
				  if ( $task->{'params'}->{$key} // q() ) ne ( $acquisition->{'params'}->{$key} // q() );
			}
			if ( !$options->{'status_only'} ) {
				return if !$self->_get_acquisition_metadata( $acquisition_id, $acquisition );
			}
		} else {
			return if !$self->_is_isolate_alignment_accessible($job_id);
		}
	}
	return $task;
}

sub _get_authorised_acquisition_job {
	my ( $self, $job_id ) = @_;
	return if !$self->_is_isolate_database;
	my $task = $self->_get_authorised_sequence_job( $job_id, 'SequenceAcquisition' );
	return if !$task;
	return if ( $task->{'params'}->{'dataset_type'}    // q() ) ne 'isolate_sequences';
	return if ( $task->{'params'}->{'dataset_version'} // q() ) ne '2';
	return $task;
}

sub _get_acquisition_metadata {
	my ( $self, $job_id, $task ) = @_;
	return if !$task || $task->{'job'}->{'status'} ne 'finished';
	my $manager = $self->{'jobManager'};
	my $params  = $task->{'params'};
	my $ids     = $manager->get_job_data( $job_id, 'isolate_ids' );
	return if ref $ids ne 'ARRAY' || !@$ids;
	return
	  if sha256_hex( join ',', @$ids ) ne ( $params->{'selection_digest'} // q() );
	my $provider = $self->_get_isolate_dataset_provider;
	return if !$provider->all_isolates_visible($ids);
	my $metadata = $manager->get_job_data( $job_id, 'dataset_metadata' );
	return if ( $metadata->{'version'}      // q() ) ne '2';
	return if ( $metadata->{'dataset_type'} // q() ) ne 'isolate_sequences';
	return if ( $metadata->{'locus'}        // q() ) ne $params->{'locus'};
	my $locus_info = $self->{'datastore'}->get_locus_info( $params->{'locus'} );
	return if !$locus_info;
	return if ( $metadata->{'data_type'} // q() ) ne $locus_info->{'data_type'};
	return
	  if defined $params->{'data_type'}
	  && $params->{'data_type'} ne $metadata->{'data_type'};
	return if ref $metadata->{'counts'} ne 'HASH';
	return
	  if ( $metadata->{'selected_isolate_count'} // -1 ) != @$ids;
	return if !$manager->job_data_exists( $job_id, 'input' );
	return if !$manager->job_data_exists( $job_id, 'membership' );
	return $metadata;
}

sub _get_acquired_dataset {
	my ( $self, $job_id, $task, $options ) = @_;
	$options //= {};
	my $metadata = $self->_get_acquisition_metadata( $job_id, $task );
	return if !$metadata;
	my $manager = $self->{'jobManager'};
	my $records = $manager->get_job_data( $job_id, 'input' );
	return if ref $records ne 'ARRAY';
	return
	  if @$records != ( $metadata->{'counts'}->{'distinct_sequences'} // -1 );
	my $dataset = {
		%$metadata,
		records => $records,
		job_id  => $job_id
	};

	if ( $options->{'membership'} ) {
		my $membership = $manager->get_job_data( $job_id, 'membership' );
		return if ref $membership ne 'HASH';
		$dataset->{'membership'} = $membership;
	}
	return $dataset;
}

sub _get_weighted_dataset_records {
	my ( $self, $dataset, $weighting ) = @_;
	my $records = $dataset->{'records'};
	if ( $weighting eq 'distinct_sequences' ) {
		return [ map { +{ %$_, weight => 1 } } @$records ];
	}
	return $records;
}

sub _get_isolate_overview_data {
	my ( $self, $dataset, $weighting ) = @_;
	my $records = $self->_get_weighted_dataset_records( $dataset, $weighting );
	return if !@$records;
	my $locus_info =
	  $self->{'datastore'}->get_locus_info( $dataset->{'locus'} );
	return if !$locus_info;
	my $context = {
		locus      => $dataset->{'locus'},
		locus_info => $locus_info,
		dataset    => $dataset,
		weighting  => $weighting
	};
	my $stats = get_sequence_stats(
		$records,
		{
			data_type => $dataset->{'data_type'}
		}
	);
	my $charts = $self->_get_overview_chart_data( $context, $records, $stats );
	return {
		context => $context,
		stats   => $stats,
		charts  => $charts
	};
}

sub _analysis_status {
	my ($self) = @_;
	my $job_id = $self->{'cgi'}->param('job_id');
	my $task   = $self->_get_authorised_acquisition_job($job_id);
	if ($task) {
		say encode_json( $self->_get_alignment_status( $job_id, $task, { acquisition => 1 } ) );
		return;
	}
	$task = $self->_get_authorised_alignment_job( $job_id, { status_only => 1 } );
	say encode_json( $self->_get_alignment_status( $job_id, $task ) );
	return;
}

sub _get_alignment_status {
	my ( $self, $job_id, $task, $options ) = @_;
	$options //= {};
	my $label = $options->{'acquisition'} ? 'sequence acquisition' : 'alignment';
	return {
		status  => 'unavailable',
		message => "The $label task is unavailable or has expired."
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
		stage  => $job->{'stage'} // "Preparing $label"
	} if $status eq 'started';
	return { status => 'finished' } if $status eq 'finished';
	return {
		status  => 'cancelled',
		message => "The $label task was cancelled."
	} if $status eq 'cancelled';
	return {
		status  => 'rejected',
		message => "The $label request was rejected. A job limit may have been reached."
	  }
	  if $status =~ /\Arejected/x;
	return {
		status  => 'failed',
		message => $options->{'acquisition'}
		? 'Sequence acquisition failed.'
		: 'Sequence alignment failed.'
	};
}

sub _analysis_results {
	my ($self) = @_;
	my $job_id = $self->{'cgi'}->param('job_id');
	my $task   = $self->_get_authorised_acquisition_job($job_id);
	if ($task) {
		if ( !$self->_print_completed_acquisition( $job_id, $task ) ) {
			$self->print_bad_status(
				{
					message => q(The acquired dataset is unavailable, incomplete or has expired.)
				}
			);
		}
		return;
	}
	$task = $self->_get_authorised_alignment_job($job_id);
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
	if ( ( $task->{'params'}->{'dataset_type'} // q() ) eq 'isolate_sequences' ) {
		return $self->_print_completed_isolate_alignment( $job_id, $task );
	}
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

sub _get_isolate_alignment_sites {
	my ( $self, $job_id, $weighting ) = @_;
	my $key =
	  $weighting eq 'distinct_sequences'
	  ? 'unique_site_stats'
	  : 'site_stats';
	my $sites = $self->{'jobManager'}->get_job_data( $job_id, $key );
	return if ref $sites ne 'ARRAY' || !@$sites;
	return $sites;
}

sub _print_completed_isolate_alignment {
	my ( $self, $job_id, $task ) = @_;
	my $params    = $task->{'params'};
	my $operation = $params->{'operation'} // 'align';
	return $self->_print_completed_isolate_translation( $job_id, $task )
	  if $operation eq 'translate';
	return if $operation ne 'align';
	my $weighting = $self->_get_isolate_weighting;
	my $sites     = $self->_get_isolate_alignment_sites( $job_id, $weighting );
	return if !$sites;
	my $summary = get_alignment_summary( $sites, { data_type => $params->{'data_type'} } );
	$self->_print_variation_summary(
		$params->{'locus'},
		$summary,
		{
			isolate_dataset => 1,
			weighting       => $weighting
		}
	);
	$self->_print_variation_landscape(
		$params->{'locus'},
		$sites,
		{
			data_type       => $params->{'data_type'},
			isolate_dataset => 1,
			weighting       => $weighting,
			job_id          => $job_id
		}
	);
	my $exports = $self->_get_isolate_export_files( $params->{'acquisition_job_id'}, $job_id, 'align', 1 );
	$self->_print_isolate_variation_downloads( $sites, $weighting, $exports );
	return 1;
}

sub _print_isolate_overview {
	my ( $self, $dataset ) = @_;
	my $weighting = $self->_get_isolate_weighting;
	my $overview  = $self->_get_isolate_overview_data( $dataset, $weighting );
	return if !$overview;
	my $description =
	  $weighting eq 'distinct_sequences'
	  ? 'Each distinct sequence contributes equally to the analysis.'
	  : 'Statistics are weighted by the number of allele designation occurrences.';
	say q(<div class="box" id="isolate_overview_summary">);
	say q(<h2>Sequence characteristics</h2>);
	say qq(<p class="comment">$description</p>);
	$self->_print_overview_summary( $overview->{'context'}, $overview->{'stats'} );
	say q(</div>);
	$self->_print_overview_charts( $overview->{'charts'} );
	return 1;
}

sub _print_completed_acquisition {
	my ( $self, $job_id, $task, $options ) = @_;
	$options //= {};
	my $dataset = $self->_get_acquired_dataset( $job_id, $task );
	return if !$dataset;
	$self->_print_acquisition_provenance( $task, $options );
	$self->_print_isolate_dataset_summary($dataset);
	if ( !@{ $dataset->{'records'} } ) {
		$self->print_bad_status( { message => q(No sequences are available for the selected locus and isolates.) } );
		return 1;
	}
	my $context = {
		locus      => $dataset->{'locus'},
		locus_info => $self->{'datastore'}->get_locus_info( $dataset->{'locus'} ),
		dataset    => $dataset
	};
	my $analyses = $self->_get_available_isolate_analyses($context);
	my $analysis = $self->_get_requested_analysis($analyses);
	my %dispatch = (
		overview  => sub { $self->_print_isolate_overview($dataset) },
		snp       => sub { $self->_start_alignment( $context, $dataset->{'records'} ) },
		codon     => sub { $self->_print_isolate_codon_usage( $dataset, $context->{'locus_info'} ) },
		translate => sub { $self->_start_isolate_translation($context) }
	);
	if ( $dispatch{$analysis} ) {
		$dispatch{$analysis}->();
	} else {
		$self->print_bad_status( { message => q(This isolate analysis is not yet available.) } );
	}
	if ( $analysis eq 'overview' ) {
		my $exports = $self->_get_isolate_export_files($job_id);
		$self->_print_analysis_downloads( [], [], $exports );
	}
	return 1;
}

sub _print_acquisition_provenance {
	my ( $self, $task, $options ) = @_;
	my $message =
	  $options->{'reused'}
	  ? 'Using a previously acquired sequence dataset.'
	  : 'Sequence acquisition completed.';
	say q(<div class="box le_dataset_provenance">);
	say q(<p><span class="fas fa-database" aria-hidden="true"></span> );
	say qq($message</p>);
	my $stop_time = $task->{'job'}->{'stop_time'};
	if ( defined $stop_time && $stop_time =~ /\A([0-9]{4}-[0-9]{2}-[0-9]{2}\s[0-9]{2}:[0-9]{2})/x ) {
		say qq(<p class="comment">Dataset acquired: $1 (server time).</p>);
	}
	say q(<p class="comment">Refresh the dataset to include subsequent sequence and designation changes.</p>);
	say q(</div>);
	return;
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
			$self->_print_alignment_wait(
				$job_id, $count,
				{
					isolate_alignment => ( $task->{'params'}->{'dataset_type'} // q() ) eq 'isolate_sequences'
					? 1
					: 0
				}
			);
			return 1;
		}
	}
	return;
}

sub _print_alignment_wait {
	my ( $self, $job_id, $count, $options ) = @_;
	$options //= {};
	my $unit =
		$options->{'acquisition'}       ? 'isolates'
	  : $options->{'isolate_alignment'} ? 'distinct sequences'
	  :                                   'allele sequences';
	say q(<div class="box" id="locus_alignment_results">);
	say qq(<div id="locus_alignment_wait" data-job-id="$job_id" ) . qq(data-instance="$self->{'instance'}">);
	say q(<div style="display:flex;align-items:center;gap:1.5em;padding:1em">);
	say q(<span class="wait_icon fas fa-sync-alt fa-spin fa-3x" )
	  . q(id="locus_alignment_spinner" aria-hidden="true"></span>);
	say q(<div>);
	say q(<p id="locus_alignment_status" role="status" aria-live="polite">)
	  . q(Waiting for an available processing slot.</p>);
	my $formatted_count = BIGSdb::Utils::commify($count);
	say qq(<p>$formatted_count $unit selected.</p>);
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
	my @files;
	if ( keys %freqs ) {
		my ( $buffer, $filename ) = $self->get_freq_table( \%freqs, $locus_info );
		if ( defined $filename ) {
			push @files,
			  {
				filename    => $filename,
				description => 'Residue frequencies'
			  };
		}
		if ($buffer) {
			say q(<details class="locus_variation_details le_details">);
			say q(<summary>);
			say q(<span class="fas fa-table" aria-hidden="true"></span>);
			say q(<span>Detailed residue frequency table</span>);
			say q(</summary>);
			say q(<div class="le_details_content scrollable">);
			say $buffer;
			say q(</div></details>);
		}
	}
	$self->_print_variation_downloads( $records, $sites, $data_type, \@files );
	return;
}

sub _print_variation_summary {
	my ( $self, $locus, $summary, $options ) = @_;
	$options //= {};
	my $cleaned     = $self->clean_locus($locus);
	my $length      = $summary->{'alignment_length'};
	my $count_label = 'Allele definitions';
	if ( $options->{'isolate_dataset'} ) {
		$count_label =
		  $options->{'weighting'} eq 'distinct_sequences'
		  ? 'Distinct sequences'
		  : 'Allele occurrences';
	}
	my @items = (
		[ $count_label,                   $summary->{'sequence_count'} ],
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
	$self->_print_metrics( \@items );
	if ( $options->{'isolate_dataset'} ) {
		my $description =
		  $options->{'weighting'} eq 'distinct_proteins'
		  ? 'Each distinct protein contributes equally.'
		  : $options->{'weighting'} eq 'distinct_sequences' ? (
			$options->{'translation'}
			? 'Each distinct nucleotide sequence contributes equally.'
			: 'Each distinct sequence contributes equally.'
		  )
		  : 'Residue frequencies are weighted by allele designation occurrences.';
		say qq(<p class="comment">$description );
	} else {
		say q(<p class="comment">Statistics describe the selected allele definitions, not isolate frequencies. );
	}
	say q(Position categories may overlap. ) . q(Mean statistics exclude positions where the metric is undefined.</p>);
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
		dbtype    => $self->{'system'}->{'dbtype'},
		sites     => $self->_get_landscape_site_data($sites),
		resource  => $resource,
		script    => $self->{'system'}->{'script_name'}
	};
	if ( $options->{'isolate_dataset'} ) {
		$data->{'weighting'} = $options->{'weighting'} // 'occurrences';
		$data->{'operation'} = $options->{'translation'} ? 'translate' : 'align';
		my $inspectable = defined $options->{'job_id'};
		$data->{'inspection_enabled'} = $inspectable ? JSON::true : JSON::false;
		if ($inspectable) {
			$resource->{'dataset_type'} = 'isolate_sequences';
		} else {
			delete $data->{'resource'};
		}
	}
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
	my %descriptions = (
		occurrences        => 'Residue frequencies are weighted by allele designation occurrences.',
		distinct_sequences => $options->{'translation'}
		? 'Each distinct nucleotide sequence contributes equally.'
		: 'Each distinct sequence contributes equally.',
		distinct_proteins => 'Each distinct protein contributes equally.'
	);
	my $description = $descriptions{ $options->{'weighting'} // 'occurrences' } // $descriptions{'occurrences'};
	say qq(<p class="comment">$description</p>);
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
	if ( !$options->{'isolate_dataset'} ) {
		$self->_print_sequence_explorer($length);
		$self->_print_site_membership_panel;
	} elsif ( $data->{'inspection_enabled'} ) {
		$self->_print_sequence_explorer(
			$length,
			{
				isolate_dataset => 1,
				operation       => $data->{'operation'}
			}
		);
		$self->_print_isolate_membership_panel;
	}
	$self->_print_region_finder( $length, $options->{'data_type'} );
	say qq(<script type="application/json" class="variation_data">$json</script>);
	say q(</div>);
	return;
}

sub _print_sequence_sort_control {
	my ($self) = @_;
	say q(<label>Sort by <select class="sequence_sort">);
	say q(<option value="identifier" selected>Allele identifier</option>);
	say q(<option value="frequency">Frequency (highest first)</option>);
	say q(</select></label>);
	return;
}

sub _print_sequence_explorer {
	my ( $self, $length, $options ) = @_;
	$options //= {};
	say q(<details class="variation_sequence_explorer le_details" hidden>);
	say q(<summary>);
	say q(<span class="fas fa-align-left" aria-hidden="true"></span>);
	say q(<span>Sequence Explorer</span>);
	say q(</summary>);
	say q(<div class="le_details_content">);
	say q(<div class="locus_variation_controls">);
	say q(<label>Sequences <select class="sequence_filter">);
	say q(<option value="all">All sequences</option>);
	say q(<option value="site" disabled>Selected residue group</option>);
	say q(<option value="alleles">Selected allele identifiers</option>);
	say q(<option value="proteins" hidden>Selected protein groups</option>);
	say q(</select></label>);

	if ( $options->{'isolate_dataset'} && $options->{'operation'} eq 'align' ) {
		$self->_print_sequence_sort_control;
	}
	say q(<label>Window <select class="sequence_width">);
	foreach my $width (qw(25 50 100 200)) {
		my $selected = $width == 50 ? ' selected' : q();
		say qq(<option value="$width"$selected>$width positions</option>);
	}
	say q(</select></label>);
	say q(<label>Rows <select class="sequence_rows">);
	foreach my $rows (qw(10 25 50 100)) {
		my $selected = $rows == 25 ? ' selected' : q();
		say qq(<option value="$rows"$selected>$rows</option>);
	}
	say q(</select></label></div>);
	$self->_print_sequence_selection;
	say q(<div class="locus_variation_controls">);
	say q(<label><input type="checkbox" class="sequence_differences"> ) . q(Differences only</label>);
	say q(<label><input type="checkbox" class="sequence_colours" checked> ) . q(Residue colours</label>);
	say q(</div>);
	say q(<p class="sequence_filter_description comment" hidden></p>);
	$self->_print_sequence_navigation($length);
	say q(<p class="sequence_status" role="status"></p>);
	say q(<div class="sequence_alignment_view" tabindex="0" ) . q(aria-label="Scrollable sequence alignment"></div>);
	say q(<div class="sequence_row_navigation"></div>);
	$self->_print_sequence_protein_members($options);

	if ( $options->{'isolate_dataset'} ) {
		my $unit =
		  $options->{'operation'} eq 'translate'
		  ? 'protein'
		  : 'allele';
		say qq(<p class="comment">Each row represents a distinct $unit. )
		  . q(The number in parentheses is the number of allele designation occurrences. )
		  . q(Select an identifier to inspect its membership.</p>);
	}
	say q(<p class="comment">Consensus is calculated from the complete alignment, )
	  . q(not just the displayed sequences. All coordinates are alignment positions.</p>);
	say q(</div></details>);
	return;
}

sub _print_sequence_protein_members {
	my ( $self, $options ) = @_;
	$options //= {};
	my $description =
	  $options->{'isolate_dataset'}
	  ? 'sequence group membership'
	  : 'protein membership';
	say q(<section class="sequence_protein_members" hidden>);
	say q(<div class="le_action_bar">);
	say q(<h4 class="sequence_protein_heading"></h4>);
	say q(<button type="button" class="button le_button le_icon_button sequence_protein_close" )
	  . qq(aria-label="Close $description">)
	  . q(<span class="fas fa-times" aria-hidden="true"></span></button>);
	say q(</div>);
	say q(<p class="sequence_protein_status" role="status"></p>);

	if ( $options->{'isolate_dataset'} ) {
		say q(<div class="locus_variation_controls">);
		say q(<label>Display <select class="sequence_membership_type">);
		say q(<option value="isolates">Matching isolates</option>);
		say q(<option value="alleles">Matching alleles</option>);
		say q(</select></label></div>);
	}
	say q(<div class="sequence_protein_actions"></div>);
	say q(<div class="sequence_protein_ids"></div>);
	say q(<div class="sequence_protein_navigation"></div>);
	say q(</section>);
	return;
}

sub _print_sequence_selection {
	my ($self) = @_;
	say q(<div class="sequence_custom_selection" hidden>);
	say q(<label class="sequence_selection_label">);
	say q(<span>Sequence identifiers</span>);
	say q(<textarea class="sequence_selection_ids" rows="3" ) . q(aria-label="Sequence identifiers"></textarea>);
	say q(</label>);
	say q(<div class="sequence_selection_actions">);
	say q(<span class="comment">Separate identifiers with whitespace.</span>);
	say q(<button type="button" class="small_submit le_button sequence_load_ids">);
	say q(<span class="fas fa-check" aria-hidden="true"></span> Load sequences);
	say q(</button></div>);
	say q(<p class="sequence_selection_status" role="status"></p>);
	say q(</div>);
	return;
}

sub _print_sequence_navigation {
	my ( $self, $length ) = @_;
	say q(<div class="sequence_navigation">);
	say q(<button type="button" class="sequence_previous" )
	  . q(aria-label="Previous sequence region">)
	  . q(<span class="fas fa-chevron-left" aria-hidden="true"></span></button>);
	say q(<label>Alignment position )
	  . q(<input type="number" class="sequence_position" )
	  . qq(min="1" max="$length" value="1"></label>);
	say q(<button type="button" class="sequence_next" )
	  . q(aria-label="Next sequence region">)
	  . q(<span class="fas fa-chevron-right" aria-hidden="true"></span></button>);
	say q(<span class="sequence_coordinates"></span>);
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
	say q(<details class="variation_region_finder le_details">);
	say q(<summary>);
	say q(<span class="fas fa-chart-line" aria-hidden="true"></span>);
	say q(<span>Region finder</span>);
	say q(</summary>);
	say q(<div class="le_details_content">);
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
	say q(<p><button type="button" class="button le_button variation_region_download">)
	  . q(<span class="fas fa-download" aria-hidden="true"></span> )
	  . q(Download region statistics</button></p>);
	say q(</div></details>);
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
	say q(<button type="button" class="button le_button le_icon_button variation_previous" )
	  . q(aria-label="Previous alignment region">)
	  . q(<span class="fas fa-chevron-left" aria-hidden="true"></span></button>);
	say q(<label>Alignment position )
	  . qq(<input type="number" class="variation_position" min="1" max="$length" value="1"></label>);
	say q(<button type="button" class="button le_button le_icon_button variation_next" )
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
	say q(<p><a class="button le_button variation_site_link" hidden>)
	  . q(<span class="fas fa-external-link-alt" aria-hidden="true"></span> )
	  . q(Open Site Explorer</a></p>);
	return;
}

sub _print_site_membership_panel {
	my ($self) = @_;
	say q(<details class="variation_site_inspection le_details" hidden>);
	say q(<summary>);
	say q(<span class="fas fa-list" aria-hidden="true"></span>);
	say q(<span>Allele and protein membership</span>);
	say q(</summary>);
	say q(<div class="le_details_content">);
	say q(<h4 class="variation_inspection_heading"></h4>);
	say q(<p class="variation_inspection_status" role="status"></p>);
	$self->_print_membership_actions;
	say q(<p class="variation_copy_status" role="status"></p>);
	say q(<div class="variation_inspection_members"></div>);
	say q(<div class="variation_inspection_navigation"></div>);
	say q(<button type="button" class="button le_button variation_inspection_copy" disabled>)
	  . q(<span class="fas fa-copy" aria-hidden="true"></span> )
	  . q(Copy displayed IDs</button>);
	say q(<div class="variation_protein_members" hidden></div>);
	say q(<div class="variation_profile_results"></div>);
	say q(</div></details>);
	say q(<p class="variation_selection_status" role="status"></p>);
	return;
}

sub _print_isolate_membership_panel {
	my ($self) = @_;
	say q(<details class="variation_site_inspection le_details" hidden>);
	say q(<summary>);
	say q(<span class="fas fa-list" aria-hidden="true"></span>);
	say q(<span>Isolate and allele membership</span>);
	say q(</summary>);
	say q(<div class="le_details_content">);
	say q(<h4 class="variation_inspection_heading"></h4>);
	say q(<p class="variation_inspection_status" role="status"></p>);
	say q(<div class="variation_isolate_metrics"></div>);
	say q(<div class="locus_variation_controls le_membership_actions">);
	say q(<label>Display <select class="variation_membership_type">);
	say q(<option value="isolates">Matching isolates</option>);
	say q(<option value="alleles">Matching alleles</option>);
	say q(</select></label>);
	say q(</div>);
	say q(<div class="variation_inspection_members"></div>);
	say q(<div class="variation_inspection_navigation"></div>);
	say q(<div class="locus_variation_controls le_membership_actions">);
	say q(<button type="button" class="button le_button variation_inspection_copy" disabled>)
	  . q(<span class="fas fa-copy" aria-hidden="true"></span> )
	  . q(<span class="variation_copy_label">Copy displayed isolate IDs</span></button>);
	say q(<button type="button" class="button le_button variation_copy_all_members" disabled>)
	  . q(<span class="fas fa-copy" aria-hidden="true"></span> )
	  . q(<span class="variation_copy_all_label">Copy all matching isolate IDs</span></button>);
	say q(<button type="button" class="button le_button variation_inspection_sequences" disabled>)
	  . q(<span class="fas fa-align-left" aria-hidden="true"></span> )
	  . q(View matching sequences</button>);
	say q(<button type="button" class="small_submit le_button variation_analyse_isolates" disabled>)
	  . q(<span class="fas fa-chart-line" aria-hidden="true"></span> )
	  . q(Analyse matching isolates</button>);
	say q(</div>);
	say q(<p class="comment">Subset analysis includes all eligible allele designations )
	  . q(for the selected locus in the matching isolates.</p>);
	say q(<p class="variation_copy_status" role="status"></p>);
	say q(</div></details>);
	return;
}

sub _print_membership_actions {
	my ($self) = @_;
	say q(<div class="locus_variation_controls le_membership_actions">);
	say q(<button type="button" class="small_submit le_button variation_analyse_alleles" disabled>)
	  . q(<span class="fas fa-chart-line" aria-hidden="true"></span> )
	  . q(Analyse these alleles</button>);
	say q(<button type="button" class="button le_button variation_copy_all" disabled>)
	  . q(<span class="fas fa-copy" aria-hidden="true"></span> )
	  . q(Copy all matching IDs</button>);
	say q(<button type="button" class="button le_button variation_inspection_sequences" disabled>)
	  . q(<span class="fas fa-align-left" aria-hidden="true"></span> )
	  . q(View matching sequences</button>);
	say q(<button type="button" class="button le_button variation_inspection_profiles" disabled>)
	  . q(<span class="fas fa-chart-bar" aria-hidden="true"></span> )
	  . q(Calculate scheme profiles</button>);
	say q(</div>);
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
	my $summary  = $resources->{'summary'};
	my $metadata = $resources->{'metadata'};
	my $cleaned  = $self->clean_locus($locus);
	say q(<div class="box" id="translation_summary">);
	say qq(<h3>$cleaned</h3>);
	say qq(<p>ORF: $metadata->{'orf'}; ) . qq(genetic code: $metadata->{'translation_table'}.</p>);
	$self->_print_metrics( $self->_get_translation_metrics($summary) );
	say q(<h3>Translation quality</h3>);
	$self->_print_metrics( $self->_get_translation_quality_metrics($summary) );
	say q(<p class="comment">Protein representation is calculated from allele definitions, )
	  . q(not isolate frequencies. Translation quality categories may overlap.</p>);
	say q(</div>);
	return;
}

sub _get_translation_metrics {
	my ( $self, $summary ) = @_;
	my $protein_count = $summary->{'aligned_protein_count'};
	my $alleles_per_protein =
	  $protein_count
	  ? BIGSdb::Utils::decimal_place( $summary->{'translated_allele_count'} / $protein_count, 2 )
	  : '-';
	my $length_range = '-';
	if ( defined $summary->{'min_length'} ) {
		$length_range =
			$summary->{'min_length'} == $summary->{'max_length'}
		  ? $summary->{'min_length'}
		  : "$summary->{'min_length'}-$summary->{'max_length'}";
	}
	my $mean_length =
	  defined $summary->{'mean_length'}
	  ? BIGSdb::Utils::decimal_place( $summary->{'mean_length'}, 2 )
	  : '-';
	return [
		[ 'Allele definitions',          $summary->{'allele_count'} ],
		[ 'Distinct non-empty proteins', $protein_count ],
		[ 'Mean alleles per protein',    $alleles_per_protein ],
		[ 'Protein length range (aa)',   $length_range ],
		[ 'Mean protein length (aa)',    $mean_length ],
		[ 'Non-empty translations',      $summary->{'translated_allele_count'} ]
	];
}

sub _get_translation_quality_metrics {
	my ( $self, $summary ) = @_;
	return [
		[ 'Empty translations',              $summary->{'empty_translation_count'} ],
		[ 'Alleles with internal stops',     $summary->{'alleles_with_internal_stops'} ],
		[ 'Alleles with terminal stops',     $summary->{'alleles_with_terminal_stop'} ],
		[ 'Alleles with ambiguous residues', $summary->{'alleles_with_ambiguity'} ],
		[ 'Alleles with incomplete codons',  $summary->{'alleles_with_incomplete_codon'} ]
	];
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
	my ( $self, $records, $sites, $data_type, $additional_files ) = @_;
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
	$self->_print_analysis_downloads( $fasta_files, $text_files, $additional_files );
	return;
}

sub _print_analysis_downloads {
	my ( $self, $fasta_files, $text_files, $export_files ) = @_;
	$export_files //= [];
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
	push @buffer, map { $self->get_file_output($_) } @$export_files;
	return if !@buffer;
	say q(<div class="box" id="resultsfooter">);
	say q(<h3>Downloads</h3>);
	if (@$export_files) {
		say q(<p class="comment">Sequence files contain distinct alleles or proteins. )
		  . q(Membership files retain all associated allele designation occurrences.</p>);
	}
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
	$self->_print_protein_variation( $locus, $resources, $job_id );
	$self->_print_protein_groups( $resources, $locus );
	$self->_print_translation_downloads($resources);
	return 1;
}

sub _print_completed_isolate_translation {
	my ( $self, $job_id, $task ) = @_;
	my $weighting = $self->_get_isolate_weighting( { translation => 1 } );
	my $resources = $self->_get_isolate_translation_resources( $job_id, $weighting );
	return if !$resources;
	my $locus = $task->{'params'}->{'locus'};
	$self->_print_isolate_translation_summary( $locus, $resources );
	if ( !@{ $resources->{'sites'} } ) {
		$self->print_bad_status( { message => q(No non-empty protein sequences are available for analysis.) } );
		my $exports =
		  $self->_get_isolate_export_files( $task->{'params'}->{'acquisition_job_id'}, $job_id, 'translate', 0 );
		$self->_print_analysis_downloads( [], [], $exports );
		return 1;
	}
	$self->_print_isolate_protein_characteristics( $locus, $resources->{'protein_groups'}, $weighting );
	my $summary = get_alignment_summary( $resources->{'sites'}, { data_type => 'peptide' } );
	$self->_print_variation_summary(
		$locus, $summary,
		{
			isolate_dataset => 1,
			translation     => 1,
			weighting       => $weighting
		}
	);
	$self->_print_variation_landscape(
		$locus,
		$resources->{'sites'},
		{
			data_type       => 'peptide',
			isolate_dataset => 1,
			translation     => 1,
			operation       => 'translate',
			weighting       => $weighting,
			job_id          => $job_id
		}
	);
	my $exports =
	  $self->_get_isolate_export_files( $task->{'params'}->{'acquisition_job_id'}, $job_id, 'translate', 1 );
	$self->_print_isolate_variation_downloads( $resources->{'sites'}, $weighting, $exports );
	return 1;
}

sub _print_protein_groups {
	my ( $self, $resources, $locus ) = @_;
	my $groups = $resources->{'protein_groups'};
	my $total  = $resources->{'summary'}->{'allele_count'};
	return if !@$groups;
	my $group_count = @$groups;
	say q(<div class="box" id="protein_groups">);
	say q(<details class="le_details">);
	say q(<summary>);
	say q(<span class="fas fa-list" aria-hidden="true"></span>);
	my $formatted_group_count = BIGSdb::Utils::commify($group_count);
	say qq(<span>Protein groups ($formatted_group_count)</span>);
	say q(</summary>);
	say q(<div class="le_details_content">);
	say q(<p>Identical translated sequences are grouped together. )
	  . q(Group identifiers are specific to this analysis.</p>);
	my $display_count = @$groups;
	$display_count = MAX_DISPLAY_PROTEIN_GROUPS
	  if $display_count > MAX_DISPLAY_PROTEIN_GROUPS;

	if ( $display_count < @$groups ) {
		my $formatted_display_count = BIGSdb::Utils::commify($display_count);
		say qq(<p>Showing the $formatted_display_count most highly represented groups. )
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
		my $alleles = join ', ', map { $self->_get_allele_info_link( $locus, $_ ) } @allele_ids;
		$alleles .= ', ...' if $truncated;
		my $group_id    = CGI::escapeHTML( $group->{'id'} );
		my $group_label = $group_id;

		if ($length) {
			$group_label =
				q(<button type="button" class="le_record_link le_load_protein" )
			  . qq(data-group-id="$group_id" title="View protein in Sequence Explorer">)
			  . qq($group_id</button>);
		}
		say qq(<tr class="td$td"><td>$group_label</td>)
		  . qq(<td>$weight</td><td>$percentage</td><td>$length</td>)
		  . qq(<td>$alleles</td></tr>);
		$td = $td == 1 ? 2 : 1;
	}
	say q(</tbody></table></div></div></details></div>);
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
	say q(<div class="locus_explorer_metrics variation_weighted_summary"></div>);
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
	my $dna = $context->{'locus_info'}->{'data_type'} eq 'DNA';
	my @residues =
	  $dna
	  ? qw(A C G T)
	  : qw(A C D E F G H I K L M N P Q R S T V W Y);
	return [] if !$stats->{'valid_count'};
	my @data;
	foreach my $residue (@residues) {
		my $count = $stats->{'counts'}->{$residue} // 0;
		my $datum = {
			label => $residue,
			value => 100 * $count / $stats->{'valid_count'},
			count => $count
		};
		$datum->{'amino_acid'} = $residue if !$dna;
		push @data, $datum;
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

sub _print_property_colour_controls {
	my ($self) = @_;
	say q(<div class="le_codon_colour_controls">);
	say q(<label for="le_codon_colouring">Chart colouring: </label>);
	say q(<select id="le_codon_colouring" class="le_codon_colouring">);
	say q(<option value="uniform">Uniform colour</option>);
	say q(<option value="properties">Amino acid properties</option>);
	say q(</select>);
	say q(<div class="variation_legend le_codon_colour_legend" hidden></div>);
	say q(</div>);
	return;
}

sub _print_overview_charts {
	my ( $self, $charts ) = @_;
	return if !@$charts;
	say q(<div class="box locus_explorer_chart_panel">);
	if ( grep { $_->{'property_colouring'} } @$charts ) {
		$self->_print_property_colour_controls;
	}
	say q(<div class="locus_explorer_charts">);
	foreach my $chart (@$charts) {
		my $class = 'locus_explorer_chart';
		$class .= ' locus_explorer_chart_wide'
		  if $chart->{'id'} eq 'locus_codon_rscu_chart';
		say qq(<section class="$class">);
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
				height => 95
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
			height => 340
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
	if ( $chart->{'y_label'} =~ /%/x ) {
		$config->{'tooltip'}->{'format'}->{'value'} = 'PERCENTAGE_FORMATTER';
	} elsif ( $chart->{'id'} eq 'locus_codon_rscu_chart' ) {
		$config->{'tooltip'}->{'format'}->{'value'} = 'RSCU_FORMATTER';
	}
	my $json = encode_json($config);
	$json =~ s/"PERCENTAGE_FORMATTER"/function(value) { return value.toFixed(2) + '%'; }/gx;
	$json =~ s/"RSCU_FORMATTER"/function(value) { return value.toFixed(3); }/gx;
	if ( $chart->{'property_colouring'} ) {
		my $residues = encode_json( [ map { $_->{'amino_acid'} } @{ $chart->{'data'} } ] );
		return "BIGSdbLocusExplorer.generatePropertyChart($json, $residues);";
	}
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

sub _print_isolate_variation_downloads {
	my ( $self, $sites, $weighting, $exports ) = @_;
	return if !@$sites;
	my $prefix = BIGSdb::Utils::get_random();
	my $label =
		$weighting eq 'distinct_proteins'  ? 'distinct proteins'
	  : $weighting eq 'distinct_sequences' ? 'distinct sequences'
	  :                                      'allele occurrences';
	my $text_files = [
		{
			filename => "${prefix}_positions.txt",
			label    => "Alignment position statistics ($label)",
			rows     => $self->_get_variation_statistics_rows($sites)
		},
		{
			filename => "${prefix}_residues.txt",
			label    => "Residue counts by position ($label)",
			rows     => $self->_get_variation_residue_rows($sites)
		}
	];
	$self->_print_analysis_downloads( [], $text_files, $exports );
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

sub _print_initial_features {
	my ($self) = @_;
	my @features = (
		{
			title       => 'Overview',
			icon        => 'fa-chart-column',
			description => 'Explore sequence lengths, composition, diversity and dataset characteristics.'
		},
		{
			title       => 'Variation',
			icon        => 'fa-align-left',
			description => 'Identify polymorphic sites and conserved regions, examine sequence diversity '
			  . 'and explore individual residues.'
		},
		{
			title       => 'Translation',
			icon        => 'fa-dna',
			description => 'Investigate protein diversity, amino acid variation and synonymous codon usage.'
		}
	);
	say q(<div class="box le_initial_features">);
	say q(<h2>Explore your sequences</h2>);
	say q(<div class="le_feature_grid">);
	foreach my $feature (@features) {
		say q(<div class="le_feature">);
		say qq(<span class="fas $feature->{'icon'} le_feature_icon" aria-hidden="true"></span>);
		say qq(<h3>$feature->{'title'}</h3>);
		say qq(<p>$feature->{'description'}</p>);
		say q(</div>);
	}
	say q(</div>);
	say q(<p class="comment">Available analyses depend on the selected locus and database configuration.</p>);
	say q(</div>);
	return;
}

sub _print_initial_locus_selection {
	my ( $self, $display_loci, $cleaned ) = @_;
	my $q = $self->{'cgi'};
	say q(<div class="box locus_explorer_selection" id="queryform">);
	say $q->start_form( -id => 'locus_explorer_initial_form' );
	$q->param( function => 'snp' );
	say $q->hidden($_) foreach qw(db page name function);
	foreach my $field (qw(query_file list_file selection isolate_paste_list allele_paste_list)) {
		say $q->hidden($field) if defined scalar $q->param($field);
	}
	say $q->hidden('allele_ids') if defined scalar $q->param('allele_ids');
	say q(<div class="le_form_grid">);
	say q(<div class="le_form_field">);
	say q(<label for="locus">Locus</label>);
	say $q->popup_menu(
		-name     => 'locus',
		-id       => 'locus',
		-values   => [ q(), @$display_loci ],
		-labels   => { %$cleaned, q() => 'Select a locus...' },
		-default  => q(),
		-override => 1,
		-required => 1
	);
	say q(</div></div>);
	say q(<p>Select a locus to explore its sequence diversity and characteristics.</p>);
	say q(<button type="submit" class="small_submit" id="locus_explorer_start">);
	say q(<span class="fas fa-search" aria-hidden="true"></span> Explore locus</button>);
	say $q->end_form;
	say q(</div>);
	return;
}

sub _print_interface {
	my ( $self, $context ) = @_;
	my $q         = $self->{'cgi'};
	my $selection = $context->{'selection'};
	my $locus     = $context->{'locus'};
	say q(<div class="box locus_explorer_selection" id="queryform">);
	say $q->start_form( -id => 'locus_explorer_form' );
	$q->param( function => 'snp' );
	say $q->hidden($_) foreach qw(db page name function);
	say $q->hidden(
		-name     => 'le_database_type',
		-id       => 'le_database_type',
		-value    => $self->{'system'}->{'dbtype'},
		-override => 1
	);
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
	$self->_print_selection_fields($context);
	$self->_print_custom_selection($selection);
	$self->_print_isolate_weighting($context)
	  if $self->_is_isolate_database;
	$self->_print_selection_actions($context);
	$self->_print_analysis_navigation($context);
	say $q->end_form;
	say q(</div>);
	return;
}

sub _get_isolate_weighting {
	my ( $self, $options ) = @_;
	$options //= {};
	my $weighting = $self->{'cgi'}->param('weighting') // 'occurrences';
	return 'distinct_sequences' if $weighting eq 'distinct_sequences';
	return 'distinct_proteins'
	  if $options->{'translation'} && $weighting eq 'distinct_proteins';
	return 'occurrences';
}

sub _print_isolate_weighting {
	my ( $self, $context ) = @_;
	my $q           = $self->{'cgi'};
	my $translation = $context->{'analysis'} eq 'translate';
	my @values      = qw(occurrences distinct_sequences);
	push @values, 'distinct_proteins' if $translation;
	say q(<div class="le_form_grid le_weighting_options">);
	say q(<div class="le_form_field">);
	say q(<label for="weighting">Weighting</label>);
	say $q->popup_menu(
		-name   => 'weighting',
		-id     => 'weighting',
		-values => \@values,
		-labels => {
			occurrences        => 'Allele occurrences',
			distinct_sequences => $translation
			? 'Distinct nucleotide sequences'
			: 'Distinct sequences',
			distinct_proteins => 'Distinct proteins'
		},
		-default  => $self->_get_isolate_weighting( { translation => $translation } ),
		-override => 1
	);
	say q(</div></div>);
	return;
}

sub _print_selection_fields {
	my ( $self, $context ) = @_;
	my $q         = $self->{'cgi'};
	my $selection = $context->{'selection'};
	say q(<div class="le_form_grid">);
	say q(<div class="le_form_field">);
	say q(<label for="locus">Locus</label>);
	say $q->popup_menu(
		-name   => 'locus',
		-id     => 'locus',
		-values => $context->{'display_loci'},
		-labels => $context->{'cleaned'}
	);
	say q(</div>);
	say q(<div class="le_form_field">);
	my $selection_label = $self->_is_isolate_database ? 'Isolate selection' : 'Allele selection';
	say qq(<label for="selection">$selection_label</label>);
	my @modes = ('all');
	push @modes, 'query' if $selection->{'query_file'};
	push @modes, 'custom';
	my $labels = {
		all    => $self->_is_isolate_database ? 'All current isolates' : 'All alleles',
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
	say q(</div></div>);
	return;
}

sub _print_custom_selection {
	my ( $self, $selection ) = @_;
	my $q = $self->{'cgi'};
	my $style =
	  $selection->{'mode'} eq 'custom'
	  ? q()
	  : q( style="display:none");
	my $field =
	  $self->_is_isolate_database
	  ? 'isolate_paste_list'
	  : 'allele_paste_list';
	my $label =
	  $self->_is_isolate_database
	  ? 'Isolate identifiers'
	  : 'Allele identifiers';
	say qq(<div id="custom_allele_selection" class="le_form_field"$style>);
	say qq(<label for="$field">$label</label>);
	say $q->textarea(
		-name     => $field,
		-id       => $field,
		-class    => 'le_selection_ids',
		-default  => $selection->{'paste_list'},
		-override => 1,
		-rows     => 4,
		-columns  => 40
	);
	say q(<span class="comment">Separate identifiers with whitespace.</span>);
	say q(</div>);
	return;
}

sub _print_selection_actions {
	my ( $self, $context ) = @_;
	my $key =
	  $self->_is_isolate_database
	  ? 'isolate_ids'
	  : 'allele_ids';
	my $selected_count =
	  scalar @{ $context->{'selection'}->{$key} };
	my $formatted_count = BIGSdb::Utils::commify($selected_count);
	my $unit =
	  $self->_is_isolate_database
	  ? 'accessible isolates'
	  : 'defined alleles';
	say q(<div class="le_action_bar">);
	say q(<div class="le_selection_count">);
	say q(<span class="fas fa-list-check" aria-hidden="true"></span> );

	if (   $self->_is_isolate_database
		&& $context->{'selection'}->{'mode'} eq 'all' )
	{
		say qq(<span><strong>$formatted_count</strong> current isolates selected.</span>);
	} else {
		my $total_count =
			$self->_is_isolate_database
		  ? $self->_get_available_isolate_count
		  : scalar @{ $context->{'available'} };
		my $formatted_total = BIGSdb::Utils::commify($total_count);
		say qq(<span><strong>$formatted_count</strong> of $formatted_total $unit selected.</span>);
	}
	say q(</div>);
	say q(<button type="submit" name="apply_selection" value="1" )
	  . q(id="locus_explorer_apply" class="small_submit le_button" style="display:none">)
	  . q(<span class="fas fa-check" aria-hidden="true"></span> )
	  . q(Apply selection</button>);
	if ( $self->_is_isolate_database && $selected_count ) {
		say q(<button type="submit" name="refresh_dataset" value="1" )
		  . q(class="small_submit le_button" )
		  . q(title="Retrieve designated allele sequences again using the current selection">)
		  . q(<span class="fas fa-sync-alt" aria-hidden="true"></span> )
		  . q(Refresh dataset</button>);
	}
	say q(</div>);
	return;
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

sub _get_isolate_translation_resources {
	my ( $self, $job_id, $weighting ) = @_;
	my $manager = $self->{'jobManager'};
	my $site_key =
		$weighting eq 'distinct_proteins'  ? 'unique_site_stats'
	  : $weighting eq 'distinct_sequences' ? 'sequence_site_stats'
	  :                                      'site_stats';
	my %resources;
	foreach my $key (qw(summary metadata protein_groups)) {
		$resources{$key} = $manager->get_job_data( $job_id, $key );
		return if !defined $resources{$key};
	}
	$resources{'sites'} = $manager->get_job_data( $job_id, $site_key );
	return if ref $resources{'summary'} ne 'HASH';
	return if ref $resources{'metadata'} ne 'HASH';
	return if ref $resources{'protein_groups'} ne 'ARRAY';
	return if ref $resources{'sites'} ne 'ARRAY';
	return if ( $resources{'metadata'}->{'operation'}    // q() ) ne 'translate';
	return if ( $resources{'metadata'}->{'dataset_type'} // q() ) ne 'isolate_sequences';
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

sub _get_weighted_protein_records {
	my ( $self, $groups, $weighting ) = @_;
	my @records;
	foreach my $group (@$groups) {
		next if !length $group->{'sequence'};
		my $weight = $group->{'weight'} // 1;
		if ( $weighting eq 'distinct_sequences' ) {
			$weight = scalar @{ $group->{'allele_ids'} };
		} elsif ( $weighting eq 'distinct_proteins' ) {
			$weight = 1;
		}
		push @records, { %$group, weight => $weight };
	}
	return \@records;
}

sub _get_isolate_weighting_label {
	my ( $self, $weighting, $options ) = @_;
	$options //= {};
	return 'Distinct proteins' if $weighting eq 'distinct_proteins';
	if ( $weighting eq 'distinct_sequences' ) {
		return $options->{'translation'}
		  ? 'Distinct nucleotide sequences'
		  : 'Distinct sequences';
	}
	return 'Allele occurrences';
}

sub _get_isolate_translation_metrics {
	my ( $self, $summary ) = @_;
	my $protein_count = $summary->{'aligned_protein_count'};
	my $mean =
	  $protein_count
	  ? BIGSdb::Utils::decimal_place( $summary->{'translated_occurrence_count'} / $protein_count, 2 )
	  : '-';
	return [
		[ 'Allele occurrences',                $summary->{'sequence_occurrence_count'} ],
		[ 'Distinct nucleotide sequences',     $summary->{'distinct_sequence_count'} ],
		[ 'Distinct non-empty proteins',       $protein_count ],
		[ 'Non-empty translation occurrences', $summary->{'translated_occurrence_count'} ],
		[ 'Empty translation occurrences',     $summary->{'empty_occurrence_count'} ],
		[ 'Mean occurrences per protein',      $mean ]
	];
}

sub _get_isolate_translation_quality_metrics {
	my ( $self, $summary ) = @_;
	return [
		[ 'Occurrences with internal stops',     $summary->{'alleles_with_internal_stops'} ],
		[ 'Occurrences with terminal stops',     $summary->{'alleles_with_terminal_stop'} ],
		[ 'Occurrences with ambiguous residues', $summary->{'alleles_with_ambiguity'} ],
		[ 'Occurrences with incomplete codons',  $summary->{'alleles_with_incomplete_codon'} ]
	];
}

sub _print_isolate_translation_summary {
	my ( $self, $locus, $resources ) = @_;
	my $summary  = $resources->{'summary'};
	my $metadata = $resources->{'metadata'};
	my $cleaned  = $self->clean_locus($locus);
	say q(<div class="box" id="translation_summary">);
	say qq(<h3>$cleaned</h3>);
	say qq(<p>ORF: $metadata->{'orf'}; ) . qq(genetic code: $metadata->{'translation_table'}.</p>);
	$self->_print_metrics( $self->_get_isolate_translation_metrics($summary) );
	say q(<h3>Translation quality</h3>);
	$self->_print_metrics( $self->_get_isolate_translation_quality_metrics($summary) );
	say q(<p class="comment">Translation quality counts represent allele designation )
	  . q(occurrences. Categories may overlap.</p>);
	say q(</div>);
	return;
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
	my $schemes   = $self->_get_site_profile_schemes($locus);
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
	my $datastore  = $self->{'datastore'};
	my $visibility = $self->_get_profile_visibility_clause($scheme_id);
	my $total      = $datastore->run_query( "SELECT COUNT(*) FROM mv_scheme_$scheme_id WHERE TRUE$visibility->{'sql'}",
		$visibility->{'params'} );
	my $matching = 0;
	if ( defined $temp_table ) {
		my $locus_name = $datastore->get_scheme_warehouse_locus_name( $scheme_id, $locus );
		my $qry =
			"SELECT COUNT(*) FROM mv_scheme_$scheme_id "
		  . "WHERE $locus_name IN (SELECT value FROM $temp_table)"
		  . $visibility->{'sql'};
		$matching = $datastore->run_query( $qry, $visibility->{'params'} );
	}
	return {
		matching   => 0 + $matching,
		total      => 0 + $total,
		proportion => $total ? $matching / $total : undef
	};
}

sub _get_profile_visibility_clause {
	my ( $self, $scheme_id ) = @_;
	my $date_restriction = $self->{'datastore'}->get_date_restriction;
	return {
		sql    => q(),
		params => []
	  }
	  if !$date_restriction
	  || $self->{'username'};
	my $scheme_info = $self->{'datastore'}->get_scheme_info( $scheme_id, { get_pk => 1 } );
	my $primary_key = $scheme_info->{'primary_key'};
	return {
		sql    => " AND $primary_key IN (SELECT profile_id FROM profiles " . 'WHERE scheme_id=? AND date_entered<=?)',
		params => [ $scheme_id, $date_restriction ]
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
	return if ( $resource->{'dataset_type'} // q() ) eq 'isolate_sequences';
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
	my $formatted_count = BIGSdb::Utils::commify($seq_count);
	say qq(<p>$formatted_count alleles included in analysis.</p>);
	my ( %site, %allele );

	foreach my $record (@$records) {
		my $residue = uc substr( $record->{'sequence'}, $pos - 1, 1 );
		$site{$residue}++;
		push @{ $allele{$residue} }, $record->{'id'};
	}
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
	say q(<div class="scrollable">);
	say q(<table class="resultstable tablesorter"><thead><tr>)
	  . q(<th>Residue</th><th>Number of alleles</th><th>Percentage of alleles</th>);
	say qq(<th>$desc{$_} profiles</th>) foreach @schemes;
	say q(</tr></thead><tbody>);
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
		my $pc                = BIGSdb::Utils::decimal_place( ( ( $site{$base} / $seq_count ) * 100 ), 2 );
		my $formatted_alleles = BIGSdb::Utils::commify( $site{$base} );
		say qq(<tr><td>$base</td><td>$formatted_alleles);
		if ( $site{$base} < 6 ) {
			my $links = join ', ', map { $self->_get_allele_info_link( $locus, $_ ) } @sortedalleles;
			say qq(<br />($links));
		}
		say qq(</td><td>$pc</td>);
		my $temp_table = $self->{'datastore'}->create_temp_list_table_from_array( 'text', \@allelelist );
		foreach my $scheme_id (@schemes) {
			my $locus_name = $self->{'datastore'}->get_scheme_warehouse_locus_name( $scheme_id, $locus );
			my $qry =
			  "SELECT COUNT(*) FROM mv_scheme_$scheme_id " . "WHERE $locus_name IN (SELECT value FROM $temp_table)";
			my $numSTs             = $self->{'datastore'}->run_query($qry);
			my $totalSTs           = $self->{'datastore'}->run_query("SELECT COUNT(*) FROM mv_scheme_$scheme_id");
			my $formatted_profiles = BIGSdb::Utils::commify($numSTs);
			my $formatted_total    = BIGSdb::Utils::commify($totalSTs);
			print "<td>$formatted_profiles / $formatted_total";
			my $pcST;

			if ( $totalSTs == 0 ) {
				$pcST = '-';
			} else {
				$pcST = BIGSdb::Utils::decimal_place( ( ( $numSTs / $totalSTs ) * 100 ), 2 );
			}
			say qq(<br />($pcST\%)</td>);
		}
		say q(</tr>);
	}
	say q(</tbody></table></div></div>);
	return;
}

sub _get_site_profile_schemes {
	my ( $self, $locus ) = @_;
	return [] if $self->{'system'}->{'dbtype'} ne 'sequences';
	my $datastore = $self->{'datastore'};
	my $set_id    = $self->get_set_id;
	my $schemes   = $datastore->run_query(
		'SELECT DISTINCT id,name FROM schemes JOIN scheme_members ON '
		  . 'scheme_id=schemes.id WHERE locus=? AND scheme_id IN '
		  . '(SELECT scheme_id FROM scheme_fields WHERE primary_key) ORDER BY name,id',
		$locus,
		{ fetch => 'all_arrayref', slice => {} }
	);
	my @available;
	foreach my $scheme (@$schemes) {
		my $scheme_id = $scheme->{'id'};
		next if $set_id && !$datastore->is_scheme_in_set( $scheme_id, $set_id );
		my $info = $datastore->get_scheme_info(
			$scheme_id,
			{
				set_id => $set_id,
				get_pk => 1
			}
		);
		next if !$info || !$info->{'primary_key'};
		push @available,
		  {
			id          => $scheme_id,
			name        => $info->{'name'},
			primary_key => $info->{'primary_key'}
		  };
	}
	return \@available;
}

sub _get_site_profile_members {
	my ( $self, $resource ) = @_;
	my $site = $self->_get_inspection_site($resource);
	return if !$site;
	my $scheme = $self->_get_inspection_profile_scheme($resource);
	return if !$scheme;
	my $pagination = $self->_get_inspection_pagination( DEFAULT_INSPECTION_LIMIT, MAX_INSPECTION_LIMIT );
	return if !$pagination;
	my $allele_ids = $self->_get_site_allele_ids( $resource, $site );
	my $response   = {
		status      => 'ok',
		scheme_id   => $scheme->{'id'},
		name        => $scheme->{'name'},
		primary_key => $scheme->{'primary_key'},
		position    => $site->{'position'},
		residue     => $site->{'residue'},
		total       => 0,
		profile_ids => [],
		%$pagination
	};
	return $response if !@$allele_ids;
	my $datastore  = $self->{'datastore'};
	my $temp_table = $datastore->create_temp_list_table_from_array( 'text', $allele_ids );
	my $members    = $self->_get_matching_profile_page( $resource->{'locus'}, $scheme, $temp_table, $pagination );
	return { %$response, %$members };
}

sub _get_matching_profile_page {
	my ( $self, $locus, $scheme, $temp_table, $pagination ) = @_;
	my $datastore   = $self->{'datastore'};
	my $scheme_id   = $scheme->{'id'};
	my $primary_key = $scheme->{'primary_key'};
	my $pk_info     = $datastore->get_scheme_field_info( $scheme_id, $primary_key );
	my $order_by    = $pk_info->{'type'} eq 'integer' ? "lpad($primary_key,20,'0')" : $primary_key;
	my $visibility  = $self->_get_profile_visibility_clause($scheme_id);
	my $locus_name  = $datastore->get_scheme_warehouse_locus_name( $scheme_id, $locus );
	my $where       = "WHERE $locus_name IN (SELECT value FROM $temp_table)" . $visibility->{'sql'};
	my $total = $datastore->run_query( "SELECT COUNT(*) FROM mv_scheme_$scheme_id $where", $visibility->{'params'} );
	my $ids   = $datastore->run_query(
		"SELECT $primary_key FROM mv_scheme_$scheme_id $where ORDER BY $order_by LIMIT ? OFFSET ?",
		[ @{ $visibility->{'params'} }, $pagination->{'limit'}, $pagination->{'offset'} ],
		{ fetch => 'col_arrayref' }
	);
	return {
		total       => 0 + $total,
		profile_ids => [ map { "$_" } @$ids ]
	};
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

sub _print_isolate_codon_usage {
	my ( $self, $dataset, $locus_info ) = @_;
	my $weighting = $self->_get_isolate_weighting;
	my $records   = $self->_get_weighted_dataset_records( $dataset, $weighting );
	my $stats     = get_codon_usage(
		$records,
		{
			orf               => $locus_info->{'orf'}               // 1,
			translation_table => $self->{'system'}->{'codon_table'} // 11
		}
	);
	$self->_print_isolate_codon_summary( $dataset->{'locus'}, $stats, $weighting );
	my $exports = $self->_get_isolate_export_files( $dataset->{'job_id'} );
	if ( !$stats->{'valid_codon_count'} ) {
		$self->print_bad_status( { message => q(No unambiguous codons are available for analysis.) } );
		$self->_print_analysis_downloads( [], [], $exports );
		return;
	}
	$self->_print_isolate_codon_charts($stats);
	$self->_print_isolate_codon_table($stats);
	$self->_print_isolate_codon_downloads( $stats, $weighting, $exports );
	return;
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
	my $seqs            = $self->_get_selected_alleles( $locus, $allele_ids );
	my $seq_count       = scalar @$seqs;
	my $plural          = $seq_count != 1 ? 's' : '';
	my $formatted_count = BIGSdb::Utils::commify($seq_count);
	say qq(<p>$formatted_count allele$plural included in analysis.</p>);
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

sub _get_isolate_codon_metrics {
	my ( $self, $stats, $weighting ) = @_;
	my $label = $self->_get_isolate_weighting_label($weighting);
	return [
		[ "$label analysed",                  $stats->{'sequence_count'} ],
		[ 'Complete codons',                  $stats->{'complete_codon_count'} ],
		[ 'Unambiguous codons',               $stats->{'valid_codon_count'} ],
		[ 'Ambiguous codons',                 $stats->{'ambiguous_codon_count'} ],
		[ 'Sequences with incomplete codons', $stats->{'incomplete_sequence_count'} ],
		[ 'Trailing nucleotides excluded',    $stats->{'incomplete_nucleotide_count'} ]
	];
}

sub _get_codon_gc_metrics {
	my ( $self, $stats ) = @_;
	my @metrics;
	foreach my $item (
		[ 'Coding GC content', 'gc_proportion' ],
		[ 'GC1',               'gc1_proportion' ],
		[ 'GC2',               'gc2_proportion' ],
		[ 'GC3',               'gc3_proportion' ]
	  )
	{
		my ( $label, $key ) = @$item;
		my $value =
		  defined $stats->{$key}
		  ? BIGSdb::Utils::decimal_place( 100 * $stats->{$key}, 2 ) . '%'
		  : '-';
		push @metrics, [ $label, $value ];
	}
	return \@metrics;
}

sub _print_isolate_codon_summary {
	my ( $self, $locus, $stats, $weighting ) = @_;
	my $cleaned = $self->clean_locus($locus);
	my $label   = $self->_get_isolate_weighting_label($weighting);
	say q(<div class="box" id="isolate_codon_summary">);
	say q(<h2>Codon usage</h2>);
	say qq(<h3>$cleaned</h3>);
	say qq(<p>ORF: $stats->{'orf'}; ) . qq(genetic code: $stats->{'translation_table'}.</p>);
	say qq(<p class="comment">Weighting: $label.</p>);
	$self->_print_metrics( $self->_get_isolate_codon_metrics( $stats, $weighting ) );
	say q(<h3>Coding sequence GC content</h3>);
	$self->_print_metrics( $self->_get_codon_gc_metrics($stats) );
	say q(<p class="comment">GC content is calculated from unambiguous )
	  . q(nucleotides within complete codons. )
	  . q(Ambiguous codons and incomplete terminal codons are excluded )
	  . q(from synonymous codon usage calculations.</p>);
	say q(</div>);
	return;
}

sub _get_isolate_codon_chart_data {
	my ( $self, $stats ) = @_;
	my @gc_data;
	foreach my $position ( 1 .. 3 ) {
		my $value = $stats->{"gc${position}_proportion"};
		push @gc_data,
		  {
			label => "GC$position",
			value => defined $value ? 100 * $value : undef
		  };
	}
	my %amino_acid_counts;
	my @rscu_data;
	foreach my $row ( @{ $stats->{'codons'} } ) {
		$amino_acid_counts{ $row->{'amino_acid'} } +=
		  $row->{'count'};
		next if !defined $row->{'rscu'};
		push @rscu_data,
		  {
			label      => "$row->{'codon'} ($row->{'amino_acid'})",
			value      => $row->{'rscu'},
			amino_acid => $row->{'amino_acid'}
		  };
	}
	my @amino_acid_data;
	foreach my $amino_acid ( sort keys %amino_acid_counts ) {
		push @amino_acid_data,
		  {
			label      => $amino_acid,
			value      => 100 * $amino_acid_counts{$amino_acid} / $stats->{'valid_codon_count'},
			amino_acid => $amino_acid
		  };
	}
	return [
		{
			id        => 'locus_codon_gc_chart',
			title     => 'GC content by codon position',
			'x_label' => 'Codon position',
			'y_label' => 'GC content (%)',
			type      => 'bar',
			data      => \@gc_data
		},
		{
			id                 => 'locus_codon_amino_acid_chart',
			title              => 'Encoded amino acid composition',
			'x_label'          => 'Amino acid',
			'y_label'          => 'Proportion of codons (%)',
			type               => 'bar',
			data               => \@amino_acid_data,
			property_colouring => 1,
		},
		{
			id                 => 'locus_codon_rscu_chart',
			title              => 'Relative synonymous codon usage',
			'x_label'          => 'Codon (amino acid)',
			'y_label'          => 'RSCU',
			type               => 'bar',
			data               => \@rscu_data,
			property_colouring => 1,
		}
	];
}

sub _print_isolate_codon_charts {
	my ( $self, $stats ) = @_;
	my $charts = $self->_get_isolate_codon_chart_data($stats);
	$self->_print_overview_charts($charts);
	return;
}

sub _print_isolate_codon_table {
	my ( $self, $stats ) = @_;
	say q(<div class="box" id="isolate_codon_table">);
	say q(<h3>Codon usage statistics</h3>);
	say q(<p class="comment">Fraction is the proportion of synonymous codons. )
	  . q(Frequency is the number per 1,000 unambiguous codons. )
	  . q(RSCU is relative synonymous codon usage; a value of 1 )
	  . q(indicates equal usage within a synonymous group.</p>);
	say q(<div class="scrollable">);
	say q(<table class="resultstable tablesorter"><thead><tr>)
	  . q(<th>Codon</th><th>Amino acid</th>)
	  . q(<th>Fraction</th><th>Frequency</th>)
	  . q(<th>RSCU</th><th>Number</th>)
	  . q(</tr></thead><tbody>);
	foreach my $row ( @{ $stats->{'codons'} } ) {
		my $amino_acid =
		  $row->{'amino_acid'} eq '*'
		  ? 'Stop'
		  : $row->{'amino_acid'};
		my $count = BIGSdb::Utils::commify( $row->{'count'} );
		say qq(<tr><td>$row->{'codon'}</td><td>$amino_acid</td>);
		foreach my $key (qw(fraction frequency rscu)) {
			my $value =
			  defined $row->{$key}
			  ? BIGSdb::Utils::decimal_place( $row->{$key}, 3 )
			  : '-';
			say qq(<td>$value</td>);
		}
		say qq(<td>$count</td></tr>);
	}
	say q(</tbody></table></div></div>);
	return;
}

sub _get_isolate_codon_rows {
	my ( $self, $stats ) = @_;
	my @rows = ( [qw(Codon Amino_acid Fraction Frequency RSCU Count)] );
	foreach my $row ( @{ $stats->{'codons'} } ) {
		push @rows, [ map { $row->{$_} // q() } qw(codon amino_acid fraction frequency rscu count) ];
	}
	return \@rows;
}

sub _get_isolate_codon_summary_rows {
	my ( $self, $stats, $weighting ) = @_;
	my @rows = ( [ 'Statistic', 'Value' ], [ 'Weighting', $weighting ] );
	foreach my $key (
		qw(orf translation_table record_count sequence_count
		complete_codon_count valid_codon_count
		ambiguous_codon_count incomplete_sequence_count
		incomplete_nucleotide_count valid_nucleotide_count
		gc_nucleotide_count gc_proportion gc1_proportion
		gc2_proportion gc3_proportion)
	  )
	{
		push @rows, [ $key, $stats->{$key} // q() ];
	}
	return \@rows;
}

sub _print_isolate_codon_downloads {
	my ( $self, $stats, $weighting, $exports ) = @_;
	my $prefix     = BIGSdb::Utils::get_random();
	my $label      = $self->_get_isolate_weighting_label($weighting);
	my $text_files = [
		{
			filename => "${prefix}_codon_usage.txt",
			label    => "Codon usage ($label)",
			rows     => $self->_get_isolate_codon_rows($stats)
		},
		{
			filename => "${prefix}_codon_summary.txt",
			label    => "Codon usage summary ($label)",
			rows     => $self->_get_isolate_codon_summary_rows( $stats, $weighting )
		}
	];
	$self->_print_analysis_downloads( [], $text_files, $exports );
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

sub _start_isolate_translation {
	my ( $self, $context ) = @_;
	my $records = $context->{'dataset'}->{'records'};
	return if !@$records;
	my $max_sequences = $self->{'config'}->{'sequence_alignment_max_sequences'} // MAX_SEQUENCES;
	if ( @$records > $max_sequences ) {
		my $formatted = BIGSdb::Utils::commify($max_sequences);
		$self->print_bad_status(
			{
				message => qq(This analysis is limited to $formatted distinct nucleotide sequences. )
				  . q(Please select fewer isolates.)
			}
		);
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
	$buffer .= q(<table class="tablesorter resultstable" id="sortTable"><thead><tr><th rowspan="2">Position</th>)
	  . qq(<th colspan="$cols" class="sorter-false">$heading</th></tr>);
	local $" = '</th><th>';
	$buffer .= qq(<tr><th>@chars</th>);
	local $" = '</th><th>%';
	$buffer .= qq(<th>\%@chars</th></tr></thead><tbody>);
	local $" = "\t";
	print $fh qq(Position\t@chars);
	local $" = "\t\%";
	say $fh qq(\t\%@chars);

	foreach my $position ( sort { $a <=> $b } keys %$freqs ) {
		my $counts = $freqs->{$position};
		my $total  = 0;
		$total += $_ foreach values %$counts;
		$buffer .= qq(<tr><td>$position</td>);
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
	}
	$buffer .= q(</tbody></table></div></div>);
	close $fh;
	return ( $buffer, "$temp.txt" );
}

sub _get_alignment_records {
	my ( $self, $context ) = @_;
	my $records = $self->_get_sequence_records($context);
	if ( $context->{'dataset'} ) {
		return [ map { +{%$_} } @$records ];
	}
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
	if ( $context->{'dataset'} ) {
		my $dataset = $context->{'dataset'};
		$data->{'dataset_type'}     = 'isolate_sequences';
		$data->{'dataset_metadata'} = $self->_get_dataset_metadata($dataset);
		if ( defined $dataset->{'job_id'} ) {
			$data->{'acquisition_job_id'} = $dataset->{'job_id'};
		} else {
			$data->{'membership'} = $dataset->{'membership'};
		}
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
	return if $function eq 'sequenceDownload';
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
	($resource_id) = $resource_id =~ /\A([0-9a-f]{64})\z/x;
	return if !defined $resource_id;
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
	my $resource = {
		locus     => $options->{'locus'},
		operation => $operation,
		data_type => $operation eq 'translate'
		? 'peptide'
		: $task->{'params'}->{'data_type'},
		records => $records
	};

	if ( ( $task->{'params'}->{'dataset_type'} // q() ) eq 'isolate_sequences' ) {
		$resource->{'dataset_type'} = 'isolate_sequences';
		$resource->{'job_id'}       = $job_id;
		$resource->{'acquisition_job_id'} =
		  $task->{'params'}->{'acquisition_job_id'};
	}
	return $resource;
}

sub _is_inspection_function {
	my ( $self, $function ) = @_;
	return scalar grep { $_ eq $function } qw(siteMembers proteinMembers sequenceWindow siteProfiles
	  siteProfileMembers matchingAlleles matchingMembers groupMembers matchingGroupMembers);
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
	if ( ( $resource->{'dataset_type'} // q() ) eq 'isolate_sequences' ) {
		my %handlers = (
			siteMembers          => sub { $self->_get_isolate_site_members($resource) },
			matchingMembers      => sub { $self->_get_all_isolate_site_members($resource) },
			sequenceWindow       => sub { $self->_get_sequence_window($resource) },
			groupMembers         => sub { $self->_get_isolate_group_members($resource) },
			matchingGroupMembers => sub { $self->_get_isolate_group_membership($resource) }
		);
		my $handler  = $handlers{$function};
		my $response = $handler ? $handler->() : undef;
		$response //= {
			status  => 'unavailable',
			message => 'The requested isolate sequence inspection is unavailable.'
		};
		say encode_json($response);
		return;
	}
	my %handlers = (
		siteMembers        => sub { $self->_get_site_members($resource) },
		proteinMembers     => sub { $self->_get_protein_members($resource) },
		sequenceWindow     => sub { $self->_get_sequence_window($resource) },
		siteProfiles       => sub { $self->_get_site_profiles($resource) },
		siteProfileMembers => sub { $self->_get_site_profile_members($resource) },
		matchingAlleles    => sub { $self->_get_matching_alleles($resource) },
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

sub _get_inspection_profile_scheme {
	my ( $self, $resource ) = @_;
	my $scheme_id = $self->{'cgi'}->param('scheme_id');
	return if !defined $scheme_id;
	return if !BIGSdb::Utils::is_int($scheme_id);
	return if $scheme_id < 1;
	my $schemes = $self->_get_site_profile_schemes( $resource->{'locus'} );
	my ($scheme) = grep { $_->{'id'} == $scheme_id } @$schemes;
	return $scheme;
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
	my $mode    = $q->param('selection_mode');
	my $list    = $q->param('sequence_ids');
	if ( defined $mode || defined $list ) {
		return if defined $pos || defined $residue;
		return if !defined $mode;
		return if $mode ne 'alleles'  && $mode ne 'proteins';
		return if $mode eq 'proteins' && $resource->{'operation'} ne 'translate';
		my $ids = $self->_get_sequence_selection_ids($list);
		return if !$ids;
		return $self->_get_selected_sequence_records( $resource, $mode, $ids );
	}
	if ( !defined $pos && !defined $residue ) {
		return $resource->{'records'};
	}
	my $site = $self->_get_inspection_site($resource);
	return if !$site;
	return $self->_get_records_at_site( $resource->{'records'}, $site );
}

sub _get_indexed_allele_ids {
	my ( $self, $index, $id ) = @_;
	my $ids = $index->{$id};
	return if ref $ids ne 'ARRAY' || !@$ids;
	foreach my $allele_id (@$ids) {
		return if !defined $allele_id || ref $allele_id || !length $allele_id;
	}
	return $ids;
}

sub _get_isolate_sequence_sort_order {
	my ( $self, $resource ) = @_;
	my $order = $self->{'cgi'}->param('sequence_sort');
	$order //=
	  $resource->{'operation'} eq 'translate'
	  ? 'frequency'
	  : 'identifier';
	return if $order ne 'identifier' && $order ne 'frequency';
	return $order;
}

sub _get_sorted_isolate_window_records {
	my ( $self, $resource, $selection, $order ) = @_;
	my $translated = $resource->{'operation'} eq 'translate';
	my $numeric    = 1;
	my $index;
	if ( !$translated ) {
		my $locus_info = $self->{'datastore'}->get_locus_info( $resource->{'locus'} );
		return if !$locus_info;
		$numeric = ( $locus_info->{'allele_id_format'} // q() ) eq 'integer';
		$index   = $selection->{'allele_index'} // $self->_get_isolate_sequence_allele_index($resource);
		return if !$index;
	}
	my @rows;
	foreach my $record ( @{ $selection->{'records'} } ) {
		my $identifier;
		my $row = $record;
		if ($translated) {
			return if $record->{'id'} !~ /\Aprotein_[1-9][0-9]*\z/x;
			$identifier = substr( $record->{'id'}, 8 );
		} else {
			my $ids = $self->_get_indexed_allele_ids( $index, $record->{'id'} );
			return if !$ids;
			my @ids = sort { $numeric ? $a <=> $b : $a cmp $b } @$ids;
			$identifier = $ids[0];
			$row        = { %$record, allele_ids => \@ids };
		}
		push @rows,
		  {
			record     => $row,
			identifier => $identifier,
			weight     => $record->{'weight'} // 1
		  };
	}
	@rows = sort {
		my $frequency_cmp =
			$order eq 'frequency'
		  ? $b->{'weight'} <=> $a->{'weight'}
		  : 0;
		my $identifier_cmp =
			$numeric
		  ? $a->{'identifier'} <=> $b->{'identifier'}
		  : $a->{'identifier'} cmp $b->{'identifier'};
		$frequency_cmp
		  || $identifier_cmp
		  || $a->{'record'}->{'id'} cmp $b->{'record'}->{'id'};
	} @rows;
	return [ map { $_->{'record'} } @rows ];
}

sub _get_sequence_window {
	my ( $self, $resource ) = @_;
	my $window = $self->_get_inspection_window($resource);
	return if !$window;
	my $pagination = $self->_get_inspection_pagination( DEFAULT_SEQUENCE_ROWS, MAX_SEQUENCE_ROWS );
	return if !$pagination;
	my $isolate_dataset = ( $resource->{'dataset_type'} // q() ) eq 'isolate_sequences';
	my $order;
	if ($isolate_dataset) {
		$order = $self->_get_isolate_sequence_sort_order($resource);
		return if !defined $order;
	}
	my $selection =
		$isolate_dataset
	  ? $self->_get_isolate_window_selection($resource)
	  : { records => scalar $self->_get_inspection_window_records($resource) };
	return if !$selection;
	my $records = $selection->{'records'};
	return if !defined $records;
	if ($isolate_dataset) {
		$records = $self->_get_sorted_isolate_window_records( $resource, $selection, $order );
		return if !defined $records;
	}
	my $page = $self->_paginate_inspection_records( $records, $pagination );
	my @fragments;
	foreach my $record (@$page) {
		my $fragment = {
			id       => "$record->{'id'}",
			sequence => substr( $record->{'sequence'}, $window->{'start'} - 1, $window->{'width'} )
		};
		if ($isolate_dataset) {
			$fragment->{'weight'} = $record->{'weight'} // 1;
			if ( $resource->{'operation'} eq 'translate' ) {
				$fragment->{'sequence_count'} =
				  scalar @{ $record->{'allele_ids'} };
			} else {
				$fragment->{'allele_ids'} = $record->{'allele_ids'};
			}
		} elsif ( $resource->{'operation'} eq 'translate' ) {
			$fragment->{'allele_count'} =
			  scalar @{ $record->{'allele_ids'} };
		}
		push @fragments, $fragment;
	}
	my $response = {
		status        => 'ok',
		operation     => $resource->{'operation'},
		data_type     => $resource->{'data_type'},
		total_records => scalar @$records,
		%$window,
		%$pagination,
		records => \@fragments
	};
	my $mode = $self->{'cgi'}->param('selection_mode');
	if ($isolate_dataset) {
		$response->{'dataset_type'} = 'isolate_sequences';
		$response->{'sort_order'}   = $order;
		if ( defined $mode ) {
			$response->{'missing_ids'} = $selection->{'missing_ids'};
		}
	} elsif ( defined $mode ) {
		my $ids = $self->_get_sequence_selection_ids( scalar $self->{'cgi'}->param('sequence_ids') );
		$response->{'missing_ids'} =
		  $self->_get_missing_sequence_ids( $records, $mode, $resource->{'operation'}, $ids );
	}
	return $response;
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

sub _get_isolate_membership_type {
	my ($self) = @_;
	my $type = $self->{'cgi'}->param('membership_type') // 'isolates';
	return if $type ne 'isolates' && $type ne 'alleles';
	return $type;
}

sub _get_isolate_alignment_membership {
	my ( $self, $resource ) = @_;
	my $acquisition_id = $resource->{'acquisition_job_id'};
	return if !defined $acquisition_id;
	my $membership = $self->{'jobManager'}->get_job_data( $acquisition_id, 'membership' );
	return if ref $membership ne 'HASH';
	return $membership;
}

sub _get_isolate_sequence_allele_index {
	my ( $self, $resource ) = @_;
	my $acquisition_id = $resource->{'acquisition_job_id'};
	return if !defined $acquisition_id;
	my $index = $self->{'jobManager'}->get_job_data( $acquisition_id, 'sequence_allele_ids' );
	if ( defined $index ) {
		return if ref $index ne 'HASH';
		return $index;
	}

	#Compatibility with acquisition resources created before the allele index.
	my $membership = $self->_get_isolate_alignment_membership($resource);
	return if !$membership;
	return get_sequence_allele_index($membership);
}

sub _get_isolate_export_data {
	my ( $self, $job_id, $spec ) = @_;
	return if !$self->_is_isolate_database;
	return if !$spec;
	my $manager = $self->{'jobManager'};
	return if !$manager;
	if ( $spec->{'resource'} eq 'acquisition' ) {
		my $task = $self->_get_authorised_acquisition_job($job_id);
		return if !$task;
		my $dataset = $self->_get_acquired_dataset( $job_id, $task, { membership => 1 } );
		return if !$dataset;
		return {
			locus      => $dataset->{'locus'},
			operation  => 'align',
			records    => $dataset->{'records'},
			membership => $dataset->{'membership'}
		};
	}
	my $task = $self->_get_authorised_alignment_job($job_id);
	return if !$task;
	return if $task->{'job'}->{'status'} ne 'finished';
	my $params = $task->{'params'};
	return if ( $params->{'dataset_type'} // q() ) ne 'isolate_sequences';
	my $operation = $params->{'operation'} // 'align';
	return if $operation ne $spec->{'resource'};
	my $acquisition_id = $params->{'acquisition_job_id'};
	return if !defined $acquisition_id;
	my $membership = $manager->get_job_data( $acquisition_id, 'membership' );
	return if ref $membership ne 'HASH';
	my $key =
	  $operation eq 'translate'
	  ? 'protein_groups'
	  : 'alignment';
	my $records = $manager->get_job_data( $job_id, $key );
	return if ref $records ne 'ARRAY';
	my $data = {
		locus      => $params->{'locus'},
		operation  => $operation,
		records    => $records,
		membership => $membership
	};

	if ( $spec->{'alignment'} ) {
		my $alignment = $manager->get_job_data( $job_id, 'alignment' );
		return if ref $alignment ne 'ARRAY';
		$data->{'alignment'} = $alignment;
	}
	return $data;
}

sub _get_export_group_members {
	my ( $self, $ids, $membership, $seen ) = @_;
	my %alleles;
	my $count = 0;
	foreach my $id (@$ids) {
		return if !defined $id || ref $id;
		return if $seen->{$id}++;
		my $members = $membership->{$id};
		return if ref $members ne 'ARRAY' || !@$members;
		foreach my $member (@$members) {
			return if ref $member ne 'HASH';
			my $isolate_id = $member->{'isolate_id'};
			my $allele_id  = $member->{'allele_id'};
			return if !defined $isolate_id || ref $isolate_id;
			return if $isolate_id !~ /\A[1-9][0-9]*\z/x;
			return if !defined $allele_id || ref $allele_id;
			return if !length $allele_id;
			return if $allele_id =~ /[\t\r\n]/x;
			$alleles{$allele_id} = 1;
			$count++;
		}
	}
	return {
		allele_ids => [ sort keys %alleles ],
		count      => $count
	};
}

sub _get_isolate_export_plan {
	my ( $self, $data ) = @_;
	return if !$data;
	return if ref $data->{'records'} ne 'ARRAY';
	return if ref $data->{'membership'} ne 'HASH';
	my $translated = $data->{'operation'} eq 'translate';
	my $membership = $data->{'membership'};
	my %seen_sequences;
	my %seen_groups;
	my %seen_alleles;
	my %sequence_groups;
	my %allele_fasta_ids;
	my @fasta;

	foreach my $record ( @{ $data->{'records'} } ) {
		return if ref $record ne 'HASH';
		my $id       = $record->{'id'};
		my $sequence = $record->{'sequence'};
		my $weight   = $record->{'weight'} // 1;
		return if !defined $id || ref $id;
		return if $seen_groups{$id}++;
		return if !defined $sequence || ref $sequence;
		return if $sequence              =~ /[\s>]/x;
		return if ref $weight || $weight !~ /\A[1-9][0-9]*\z/x;

		if ($translated) {
			return if $id !~ /\Aprotein_[1-9][0-9]*\z/x;
		} else {
			return if $id !~ /\Asequence_[1-9][0-9]*\z/x;
			return if !length $sequence;
		}
		my $ids = $self->_get_membership_sequence_ids( $record, $data->{'operation'} );
		return if !$ids;
		my $members = $self->_get_export_group_members( $ids, $membership, \%seen_sequences );
		return if !$members;
		return if $members->{'count'} != $weight;
		foreach my $allele_id ( @{ $members->{'allele_ids'} } ) {
			return if $seen_alleles{$allele_id}++;
		}
		if ($translated) {
			my $fasta_id = length $sequence ? $id : q();
			foreach my $sequence_id (@$ids) {
				$sequence_groups{$sequence_id} = {
					protein_group => $id,
					fasta_id      => $fasta_id
				};
			}
			if ( length $sequence ) {
				push @fasta,
				  {
					id       => $id,
					sequence => $sequence,
					weight   => $weight
				  };
			}
		} else {
			foreach my $allele_id ( @{ $members->{'allele_ids'} } ) {
				my $fasta_id = CGI::escape($allele_id);
				$allele_fasta_ids{$allele_id} = $fasta_id;
				push @fasta,
				  {
					id       => $fasta_id,
					sequence => $sequence
				  };
			}
		}
	}
	return if keys %seen_sequences != keys %$membership;
	return {
		fasta            => \@fasta,
		sequence_groups  => \%sequence_groups,
		allele_fasta_ids => \%allele_fasta_ids,
		membership       => $membership,
		translated       => $translated
	};
}

sub _get_aligned_export_proteins {
	my ( $self, $plan, $alignment ) = @_;
	return if ref $alignment ne 'ARRAY';
	my %expected = map { $_->{'id'} => $_ } @{ $plan->{'fasta'} };
	my %seen;
	my @records;
	foreach my $record (@$alignment) {
		return if ref $record ne 'HASH';
		my $id = $record->{'id'};
		return if !defined $id || ref $id;
		return if !$expected{$id};
		return if $seen{$id}++;
		my $sequence = $record->{'sequence'};
		return if !defined $sequence || ref $sequence;
		return if !length $sequence  || $sequence =~ /[\s>]/x;
		return
		  if ( $record->{'weight'} // 1 ) != $expected{$id}->{'weight'};
		push @records,
		  {
			id       => $id,
			sequence => $sequence
		  };
	}
	return if keys %seen != keys %expected;
	return \@records;
}

sub _print_isolate_export_fasta {
	my ( $self, $records ) = @_;
	foreach my $record (@$records) {
		say ">$record->{'id'}";
		say $record->{'sequence'};
	}
	return;
}

sub _print_isolate_export_membership {
	my ( $self, $plan ) = @_;
	if ( $plan->{'translated'} ) {
		$self->_print_protein_export_membership($plan);
	} else {
		$self->_print_allele_export_membership($plan);
	}
	return;
}

sub _print_allele_export_membership {
	my ( $self, $plan ) = @_;
	my $fasta_ids        = $plan->{'allele_fasta_ids'};
	my $include_fasta_id = any { $_ ne $fasta_ids->{$_} } keys %$fasta_ids;
	my @fields           = qw(allele_id isolate_id);
	push @fields, 'fasta_id' if $include_fasta_id;
	say join "\t", @fields;
	my $membership = $plan->{'membership'};
	foreach my $sequence_id ( sort keys %$membership ) {
		foreach my $member ( @{ $membership->{$sequence_id} } ) {
			my $allele_id = $member->{'allele_id'};
			my @row       = ( $allele_id, $member->{'isolate_id'} );
			push @row, $fasta_ids->{$allele_id} if $include_fasta_id;
			say join "\t", @row;
		}
	}
	return;
}

sub _print_protein_export_membership {
	my ( $self, $plan ) = @_;
	say join "\t", qw(protein_group allele_id isolate_id status);
	my $membership = $plan->{'membership'};
	foreach my $sequence_id ( sort keys %$membership ) {
		my $group = $plan->{'sequence_groups'}->{$sequence_id};
		my $status =
		  length $group->{'fasta_id'}
		  ? 'included'
		  : 'empty_translation';
		foreach my $member ( @{ $membership->{$sequence_id} } ) {
			say join "\t", $group->{'protein_group'}, $member->{'allele_id'}, $member->{'isolate_id'}, $status;
		}
	}
	return;
}

sub _sequence_download {
	my ($self) = @_;
	my $q      = $self->{'cgi'};
	my $spec   = $self->_get_isolate_export_spec( scalar $q->param('export') );
	my $data   = $self->_get_isolate_export_data( scalar $q->param('job_id'), $spec );
	my $plan   = $self->_get_isolate_export_plan($data);
	if ( !$plan ) {
		say 'ERROR: The requested sequence export is unavailable or has expired.';
		return;
	}
	if ( $spec->{'membership'} ) {
		$self->_print_isolate_export_membership($plan);
		return;
	}
	my $records = $plan->{'fasta'};
	if ( $spec->{'alignment'} ) {
		$records = $self->_get_aligned_export_proteins( $plan, $data->{'alignment'} );
	}
	if ( !$records || !@$records ) {
		say 'ERROR: No sequences are available for this export.';
		return;
	}
	$self->_print_isolate_export_fasta($records);
	return;
}

sub _get_isolate_export_files {
	my ( $self, $acquisition_id, $alignment_id, $operation, $has_alignment ) = @_;
	return [] if !defined $acquisition_id;
	my @exports = map { [ $acquisition_id, $_ ] } qw(alleles allele_membership);
	if ( defined $alignment_id ) {
		if ( $operation eq 'align' ) {
			push @exports, [ $alignment_id, 'allele_alignment' ];
		} elsif ( $operation eq 'translate' ) {
			if ($has_alignment) {
				push @exports, [ $alignment_id, 'proteins' ], [ $alignment_id, 'protein_alignment' ];
			}
			push @exports, [ $alignment_id, 'protein_membership' ];
		}
	}
	my @files;
	foreach my $export (@exports) {
		my ( $job_id, $type ) = @$export;
		my $spec        = $self->_get_isolate_export_spec($type);
		my $db          = CGI::escape( $self->{'instance'} );
		my $encoded_job = CGI::escape($job_id);
		my $script      = $self->{'system'}->{'script_name'} // q();
		my $url =
			"$script?db=$db&page=plugin&name=LocusExplorer"
		  . "&function=sequenceDownload&job_id=$encoded_job&export=$type";
		push @files,
		  {
			filename    => "${job_id}_$spec->{'filename'}",
			description => $spec->{'label'},
			url         => CGI::escapeHTML($url),
			on_demand   => 1
		  };
	}
	return \@files;
}

sub _get_membership_sequence_ids {
	my ( $self, $record, $operation ) = @_;
	if ( $operation eq 'translate' ) {
		my $ids = $record->{'allele_ids'};
		return if ref $ids ne 'ARRAY' || !@$ids;
		return $ids;
	}
	return if !defined $record->{'id'};
	return [ $record->{'id'} ];
}

sub _get_matching_isolate_membership {
	my ( $self, $matching, $membership, $operation ) = @_;
	$operation //= 'align';
	my %isolates;
	my %alleles;
	my %sequences;
	my $occurrences = 0;
	foreach my $record (@$matching) {
		my $ids = $self->_get_membership_sequence_ids( $record, $operation );
		return if !$ids;
		my $record_occurrences = 0;
		foreach my $id (@$ids) {
			return if !defined $id || ref $id;
			return if $sequences{$id}++;
			my $members = $membership->{$id};
			return if ref $members ne 'ARRAY' || !@$members;
			foreach my $member (@$members) {
				return if ref $member ne 'HASH';
				my $isolate_id = $member->{'isolate_id'};
				my $allele_id  = $member->{'allele_id'};
				return if !defined $isolate_id || !defined $allele_id;
				return if !BIGSdb::Utils::is_int($isolate_id);
				return if $isolate_id < 1;
				return if ref $allele_id;
				$isolates{$isolate_id} = 1;
				$alleles{$allele_id}   = 1;
				$record_occurrences++;
			}
		}
		return if $record_occurrences != ( $record->{'weight'} // 1 );
		$occurrences += $record_occurrences;
	}
	my $result = {
		isolate_ids      => [ sort { $a <=> $b } keys %isolates ],
		allele_ids       => [ sort keys %alleles ],
		occurrence_count => $occurrences,
		sequence_count   => scalar keys %sequences
	};
	$result->{'protein_count'} = scalar @$matching
	  if $operation eq 'translate';
	return $result;
}

sub _get_isolate_site_membership {
	my ( $self, $resource ) = @_;
	return if defined scalar $self->{'cgi'}->param('group_id');
	my $operation = $resource->{'operation'};
	return if $operation ne 'align' && $operation ne 'translate';
	my $site = $self->_get_inspection_site($resource);
	return if !$site;
	my $matching = $self->_get_records_at_site( $resource->{'records'}, $site );
	my $result   = $self->_get_isolate_membership_response( $resource, $matching );
	return if !$result;
	$result->{'position'} = $site->{'position'};
	$result->{'residue'}  = $site->{'residue'};
	return $result;
}

sub _get_isolate_group_membership {
	my ( $self, $resource ) = @_;
	my $q = $self->{'cgi'};
	return if defined scalar $q->param('pos');
	return if defined scalar $q->param('residue');
	my $group_id = $q->param('group_id');
	return if !defined $group_id;
	return if length $group_id > 100;
	my @matching = grep { $_->{'id'} eq $group_id } @{ $resource->{'records'} };
	return if @matching != 1;
	my $result = $self->_get_isolate_membership_response( $resource, \@matching );
	return if !$result;
	$result->{'group_id'} = $group_id;
	return $result;
}

sub _get_isolate_group_members {
	my ( $self, $resource ) = @_;
	my $pagination = $self->_get_inspection_pagination( DEFAULT_INSPECTION_LIMIT, MAX_INSPECTION_LIMIT );
	return if !$pagination;
	my $result = $self->_get_isolate_group_membership($resource);
	return if !$result;
	$result->{'ids'} = $self->_paginate_inspection_records( $result->{'ids'}, $pagination );
	return { %$result, %$pagination };
}

sub _get_isolate_membership_response {
	my ( $self, $resource, $matching ) = @_;
	my $operation = $resource->{'operation'};
	my $type      = $self->_get_isolate_membership_type;
	return if !$type;
	my $membership = $self->_get_isolate_alignment_membership($resource);
	return if !$membership;
	my $members = $self->_get_matching_isolate_membership( $matching, $membership, $operation );
	return if !$members;
	my $ids =
		$type eq 'isolates'
	  ? $members->{'isolate_ids'}
	  : $members->{'allele_ids'};
	my $result = {
		status           => 'ok',
		dataset_type     => 'isolate_sequences',
		locus            => $resource->{'locus'},
		operation        => $operation,
		membership_type  => $type,
		isolate_count    => scalar @{ $members->{'isolate_ids'} },
		allele_count     => scalar @{ $members->{'allele_ids'} },
		occurrence_count => $members->{'occurrence_count'},
		sequence_count   => $members->{'sequence_count'},
		total            => scalar @$ids,
		ids              => $ids
	};
	$result->{'protein_count'} = $members->{'protein_count'}
	  if $operation eq 'translate';
	return $result;
}

sub _get_isolate_site_members {
	my ( $self, $resource ) = @_;
	my $pagination = $self->_get_inspection_pagination( DEFAULT_INSPECTION_LIMIT, MAX_INSPECTION_LIMIT );
	return if !$pagination;
	my $result = $self->_get_isolate_site_membership($resource);
	return if !$result;
	$result->{'ids'} = $self->_paginate_inspection_records( $result->{'ids'}, $pagination );
	return { %$result, %$pagination };
}

sub _get_all_isolate_site_members {
	my ( $self, $resource ) = @_;
	return $self->_get_isolate_site_membership($resource);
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
	my $group_id   = $self->{'cgi'}->param('group_id');
	my $allele_ids = $self->_get_protein_group_allele_ids( $resource, $group_id );
	return if !defined $allele_ids;
	my $pagination = $self->_get_inspection_pagination( DEFAULT_INSPECTION_LIMIT, MAX_INSPECTION_LIMIT );
	return if !$pagination;
	my $ids = $self->_sort_matching_allele_ids( $resource->{'locus'}, $allele_ids );
	return {
		status       => 'ok',
		group_id     => $group_id,
		total        => scalar @$ids,
		allele_count => scalar @$ids,
		%$pagination,
		allele_ids => $self->_paginate_inspection_records( $ids, $pagination )
	};
}

sub _get_protein_group_allele_ids {
	my ( $self, $resource, $group_id ) = @_;
	return if $resource->{'operation'} ne 'translate';
	return if !defined $group_id;
	return if $group_id !~ /\Aprotein_[1-9][0-9]*\z/x;
	my ($group) = grep { $_->{'id'} eq $group_id } @{ $resource->{'records'} };
	return if !$group;
	return $group->{'allele_ids'};
}

sub _get_matching_alleles {
	my ( $self, $resource ) = @_;
	my $q        = $self->{'cgi'};
	my $group_id = $q->param('group_id');
	my $allele_ids;
	if ( defined $group_id ) {
		return if defined scalar $q->param('pos');
		return if defined scalar $q->param('residue');
		$allele_ids = $self->_get_protein_group_allele_ids( $resource, $group_id );
	} else {
		my $site = $self->_get_inspection_site($resource);
		return if !$site;
		$allele_ids = $self->_get_site_allele_ids( $resource, $site );
	}
	return if !defined $allele_ids;
	my $ids = $self->_sort_matching_allele_ids( $resource->{'locus'}, $allele_ids );
	return {
		status       => 'ok',
		locus        => $resource->{'locus'},
		allele_count => scalar @$ids,
		allele_ids   => $ids
	};
}

sub _sort_matching_allele_ids {
	my ( $self, $locus, $allele_ids ) = @_;
	my $locus_info = $self->{'datastore'}->get_locus_info($locus);
	my %seen;
	my @ids = grep { !$seen{$_}++ } @$allele_ids;
	@ids =
	  $locus_info->{'allele_id_format'} eq 'integer'
	  ? sort { $a <=> $b } @ids
	  : sort @ids;
	return [ map { "$_" } @ids ];
}

sub _get_missing_sequence_ids {
	my ( $self, $records, $mode, $operation, $ids ) = @_;
	my %missing = %$ids;
	foreach my $record (@$records) {
		if ( $mode eq 'alleles' && $operation eq 'translate' ) {
			delete $missing{$_} foreach @{ $record->{'allele_ids'} };
		} else {
			delete $missing{ $record->{'id'} };
		}
	}
	return [ sort keys %missing ];
}

sub _get_isolate_dataset_provider {
	my ($self) = @_;
	return BIGSdb::IsolateSequenceDataset->new(
		{
			db        => $self->{'db'},
			datastore => $self->{'datastore'},
			view      => $self->{'system'}->{'view'}
		}
	);
}

sub _get_dataset_metadata {
	my ( $self, $dataset ) = @_;
	return {
		version                => 2,
		dataset_type           => 'isolate_sequences',
		locus                  => $dataset->{'locus'},
		data_type              => $dataset->{'data_type'},
		counts                 => $dataset->{'counts'},
		options                => $dataset->{'options'},
		selected_isolate_count => $dataset->{'selected_isolate_count'},
		excluded_isolate_count => $dataset->{'excluded_isolate_count'}
	};
}

sub _is_isolate_alignment_accessible {
	my ( $self, $job_id ) = @_;
	my $membership = $self->{'jobManager'}->get_job_data( $job_id, 'membership' );
	return if ref $membership ne 'HASH';
	my $ids = get_dataset_isolate_ids($membership);
	return if !@$ids;
	my $provider  = $self->_get_isolate_dataset_provider;
	my $validated = $provider->validate_isolate_ids($ids);
	return @{ $validated->{'invalid'} } ? 0 : 1;
}
1;
