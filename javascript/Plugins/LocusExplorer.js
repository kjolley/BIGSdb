/*LocusExplorer.js - Locus Explorer plugin for BIGSdb
Written by Keith Jolley
Copyright (c) 2018-2026, University of Oxford
E-mail: keith.jolley@biology.ox.ac.uk

This file is part of Bacterial Isolate Genome Sequence Database (BIGSdb).

BIGSdb is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

BIGSdb is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with BIGSdb.  If not, see <http://www.gnu.org/licenses/>.

Version 2.0.0.
*/

var BIGSdbLocusExplorer = (function() {
	'use strict';

	const metrics = {
		entropy: {
			label: 'Shannon entropy (bits)',
			scale: 1
		},
		conservation: {
			label: 'Conservation (%)',
			scale: 100
		},
		diversity: {
			label: 'Pairwise diversity',
			scale: 1
		},
		gap_proportion: {
			label: 'Gap proportion (%)',
			scale: 100
		},
		ambiguous_proportion: {
			label: 'Ambiguous proportion (%)',
			scale: 100
		},
		coverage: {
			label: 'Coverage (%)',
			scale: 100
		},
		stop_proportion: {
			label: 'Stop proportion (%)',
			scale: 100
		}
	};

	const nucleotideColours = {
		A: '#38956d',
		C: '#468bc4',
		G: '#c28b30',
		T: '#ba6375'
	};

	const proteinColours = {
		A: '#38956d',
		V: '#38956d',
		L: '#38956d',
		I: '#38956d',
		M: '#38956d',
		F: '#8672b5',
		W: '#8672b5',
		Y: '#8672b5',
		K: '#468bc4',
		R: '#468bc4',
		H: '#468bc4',
		D: '#ba6375',
		E: '#ba6375',
		S: '#419e9e',
		T: '#419e9e',
		N: '#419e9e',
		Q: '#419e9e',
		C: '#c28b30',
		G: '#8c949d',
		P: '#a97954'
	};

	const svgNS = 'http://www.w3.org/2000/svg';

	function colour(residue, type) {
		if (residue === '-') {
			return '#939ba5';
		}

		if (residue === '*') {
			return '#b34e4e';
		}

		const palette = type === 'DNA'
			? nucleotideColours
			: proteinColours;

		return palette[residue] || '#b5a78b';
	}

	function svgElement(name, attributes, text) {
		const node = document.createElementNS(svgNS, name);

		Object.keys(attributes || {}).forEach(function(key) {
			node.setAttribute(key, attributes[key]);
		});

		if (text !== undefined) {
			node.textContent = text;
		}

		return node;
	}

	function format(value, places) {
		if (value === null || value === undefined ||
			!Number.isFinite(Number(value))) {
			return '\u2014';
		}

		return Number(value).toFixed(places);
	}

	function sortedResidues(site) {
		return Object.keys(site.counts).sort(function(a, b) {
			return site.counts[b] - site.counts[a] ||
				a.localeCompare(b);
		});
	}

	function smoothedValues(sites, metric, width) {
		const half = Math.floor(width / 2);
		const sums = [0];
		const counts = [0];

		sites.forEach(function(site, i) {
			const value = site[metric];
			const valid = value !== null &&
				value !== undefined &&
				Number.isFinite(Number(value));

			sums.push(sums[i] + (valid ? Number(value) : 0));
			counts.push(counts[i] + (valid ? 1 : 0));
		});

		return sites.map(function(site, i) {
			const start = Math.max(0, i - half);
			const end = Math.min(sites.length, i + half + 1);
			const count = counts[end] - counts[start];

			return count
				? (sums[end] - sums[start]) / count
				: null;
		});
	}


	function qualifiesForRegion(site, options) {
		if (!site.valid_count) {
			return false;
		}

		if (site.coverage < options.minCoverage ||
			site.gap_proportion > options.maxGaps) {
			return false;
		}

		const metric = options.type === 'conserved'
			? 'conservation'
			: 'entropy';

		const threshold = options.type === 'conserved'
			? options.minConservation
			: options.minEntropy;

		const value = site[metric];

		return value !== null &&
			value !== undefined &&
			Number.isFinite(Number(value)) &&
			value >= threshold;
	}

	function findRegions(sites, options) {
		const regions = [];
		let start = null;

		function finish(end) {
			if (start === null) {
				return;
			}

			const length = end - start + 1;

			if (length >= options.minLength) {
				regions.push(
					summariseRegion(sites.slice(start, end + 1))
				);
			}

			start = null;
		}

		sites.forEach(function(site, index) {
			if (qualifiesForRegion(site, options)) {
				if (start === null) {
					start = index;
				}
			} else {
				finish(index - 1);
			}
		});

		finish(sites.length - 1);

		return regions;
	}


	function summariseRegion(sites) {
		const region = {
			start: sites[0].position,
			end: sites[sites.length - 1].position,
			length: sites.length,
			minConservation: 1,
			minCoverage: 1,
			maxGaps: 0,
			minEntropy: Infinity,
			meanEntropy: 0,
			meanConservation: 0,
			consensus: ''
		};

		sites.forEach(function(site) {
			region.minConservation = Math.min(
				region.minConservation,
				site.conservation
			);

			region.minCoverage = Math.min(
				region.minCoverage,
				site.coverage
			);

			region.maxGaps = Math.max(
				region.maxGaps,
				site.gap_proportion
			);

			region.minEntropy = Math.min(
				region.minEntropy,
				site.entropy
			);

			region.meanEntropy += site.entropy;
			region.meanConservation += site.conservation;
			region.consensus += site.consensus;
		});

		region.meanEntropy /= sites.length;
		region.meanConservation /= sites.length;

		return region;
	}


	function Landscape(root) {
		this.root = root;
		this.$root = $(root);

		this.data = JSON.parse(
			this.$root.find('.variation_data').text()
		);

		this.weighting = 'alleles';

		this.datasets = {
			alleles: this.data.sites
		};

		if (Array.isArray(this.data.unique_sites)) {
			this.datasets.proteins = this.data.unique_sites;
		}

		this.sites = this.datasets.alleles;
		this.selected = 1;
		this.start = 1;
		this.width = 25;
		this.chart = null;
		this.inspection = null;
		this.inspectionRequest = null;
		this.profileRequest = null;
		this.proteinRequest = null;
		this.displayedIds = [];
		this.bindControls();
		this.bindInspectionControls();
		this.renderLegend();
		this.renderChart();
		this.selectPosition(1);
		this.initialiseRegionFinder();
		this.renderWeightedSummary();
	}


	Landscape.prototype.canInspect = function() {
		const resource = this.data.resource;

		return Boolean(
			resource &&
			(resource.job_id || resource.resource_id)
		);
	};

	Landscape.prototype.requestInspection = function(functionName, parameters) {
		const resource = this.data.resource;

		const data = Object.assign(
			{},
			resource,
			parameters,
			{ function: functionName }
		);

		return $.ajax({
			url: this.data.script,
			method: 'GET',
			dataType: 'json',
			cache: false,
			data: data
		});
	};



	Landscape.prototype.initialiseRegionFinder = function() {
		const self = this;

		const $finder = this.$root.find(
			'.variation_region_finder'
		);

		if (!$finder.length) {
			return;
		}

		this.regions = [];

		$finder.find('.variation_region_type').on(
			'change',
			function() {
				const conserved = this.value === 'conserved';

				$finder.find('.region_min_conservation')
					.closest('label')
					.prop('hidden', !conserved);

				$finder.find('.region_min_entropy')
					.closest('label')
					.prop('hidden', conserved);

				$finder.find('.region_min_length').val(
					Math.min(
						conserved ? 15 : 5,
						self.sites.length
					)
				);

				self.updateRegions();
			}
		);

		$finder.find('input').on('change', function() {
			self.updateRegions();
		});

		$finder.find('.variation_region_download').on(
			'click',
			function() {
				self.downloadRegions();
			}
		);

		this.updateRegions();
	};

	Landscape.prototype.getRegionOptions = function() {
		const $finder = this.$root.find(
			'.variation_region_finder'
		);

		const inputs = $finder.find('input').get();

		const valid = inputs.every(function(input) {
			return input.checkValidity() &&
				input.value !== '';
		});

		if (!valid) {
			return null;
		}

		function value(selector) {
			return Number($finder.find(selector).val());
		}

		return {
			type: $finder.find('.variation_region_type').val(),
			minConservation: value('.region_min_conservation') / 100,
			minEntropy: value('.region_min_entropy'),
			minCoverage: value('.region_min_coverage') / 100,
			maxGaps: value('.region_max_gaps') / 100,
			minLength: value('.region_min_length')
		};
	};


	Landscape.prototype.updateRegions = function() {
		const options = this.getRegionOptions();

		if (!options) {
			this.regions = [];

			this.$root.find('.variation_region_status').text(
				'Please enter valid region thresholds.'
			);

			this.$root.find(
				'.variation_region_results, .variation_region_overview'
			).empty();

			this.$root.find('.variation_region_download')
				.prop('disabled', true);

			return;
		}

		this.regionOptions = options;
		this.regions = findRegions(this.sites, options);

		const totalLength = this.regions.reduce(
			function(total, region) {
				return total + region.length;
			},
			0
		);

		const percentage = 100 * totalLength /
			this.sites.length;

		this.$root.find('.variation_region_status').text(
			this.regions.length + ' qualifying region(s), covering ' +
			totalLength + ' alignment positions (' +
			format(percentage, 2) + '%).'
		);

		this.$root.find('.variation_region_download')
			.prop('disabled', !this.regions.length);

		this.renderRegionOverview();
		this.renderRegionTable();
	};


	Landscape.prototype.renderRegionOverview = function() {
		const self = this;
		const width = 1000;
		const length = this.sites.length;

		const colour = this.regionOptions.type === 'conserved'
			? '#38956d'
			: '#c28b30';

		const svg = svgElement('svg', {
			viewBox: '0 0 1000 44',
			width: '100%',
			role: 'group',
			'aria-label': 'Distribution of qualifying regions'
		});

		svg.appendChild(svgElement('rect', {
			x: 0,
			y: 5,
			width: width,
			height: 20,
			rx: 3,
			class: 'variation_region_track'
		}));

		this.regions.forEach(function(region) {
			const x = (region.start - 1) / length * width;
			const regionWidth = region.length / length * width;

			const rect = svgElement('rect', {
				x: x,
				y: 5,
				width: regionWidth,
				height: 20,
				fill: colour,
				rx: 1,
				tabindex: '0',
				role: 'button',
				class: 'variation_region_block',
				'aria-label': 'View region ' +
					region.start + ' to ' + region.end
			});

			rect.appendChild(svgElement('title', {},
				'Positions ' + region.start + '\u2013' +
				region.end + ' (' + region.length + ' positions)'
			));

			rect.addEventListener('click', function() {
				self.selectRegion(region);
			});

			rect.addEventListener('keydown', function(event) {
				if (event.key === 'Enter' || event.key === ' ') {
					event.preventDefault();
					self.selectRegion(region);
				}
			});

			svg.appendChild(rect);
		});

		svg.appendChild(svgElement('text', {
			x: 0,
			y: 40,
			class: 'variation_region_axis'
		}, '1'));

		svg.appendChild(svgElement('text', {
			x: width,
			y: 40,
			'text-anchor': 'end',
			class: 'variation_region_axis'
		}, length));

		this.$root.find('.variation_region_overview')
			.empty()
			.append(svg);
	};


	Landscape.prototype.renderRegionTable = function() {
		const self = this;

		const $results = this.$root.find(
			'.variation_region_results'
		).empty();

		if (!this.regions.length) {
			$('<p>').text(
				'No regions meet the selected thresholds.'
			).appendTo($results);

			return;
		}

		const conserved = this.regionOptions.type === 'conserved';

		const $table = $('<table>', {
			class: 'resultstable tablesorter'
		});

		const $head = $('<tr>').appendTo(
			$('<thead>').appendTo($table)
		);

		const headings = [
			'Start',
			'End',
			'Length',
			conserved ? 'Min. conservation (%)' : 'Min. entropy (bits)',
			'Min. coverage (%)',
			'Max. gaps (%)',
			'Mean entropy (bits)',
			'View'
		];

		headings.forEach(function(heading) {
			$('<th>').text(heading).appendTo($head);
		});

		const $body = $('<tbody>').appendTo($table);

		this.regions.forEach(function(region, index) {
			const $row = $('<tr>', {
				class: index % 2 ? 'td2' : 'td1'
			});

			const values = [
				region.start,
				region.end,
				region.length,
				conserved
					? format(region.minConservation * 100, 2)
					: format(region.minEntropy, 3),
				format(region.minCoverage * 100, 2),
				format(region.maxGaps * 100, 2),
				format(region.meanEntropy, 3)
			];

			values.forEach(function(value) {
				$('<td>').text(value).appendTo($row);
			});

			const $button = $('<button>', {
				type: 'button',
				title: 'View alignment region',
				'aria-label': 'View positions ' +
					region.start + ' to ' + region.end
			}).text('View');

			$button.on('click', function() {
				self.selectRegion(region);
			});

			$('<td>').append($button).appendTo($row);

			$body.append($row);
		});

		$results.append($table);

		$table.tablesorter({
			headers: {
				7: { sorter: false }
			}
		});
	};


	Landscape.prototype.selectRegion = function(region) {
		const centre = Math.round(
			(region.start + region.end) / 2
		);

		if (this.chart && this.sites.length > 1) {
			const start = Math.max(1, region.start - 1);
			const end = Math.min(
				this.sites.length,
				region.end + 1
			);

			if (end > start) {
				this.chart.zoom([start, end]);
			}
		}

		this.selectPosition(centre);

		const chart = this.$root.find('.variation_chart')[0];

		if (chart) {
			chart.scrollIntoView({
				block: 'nearest'
			});
		}
	};


	Landscape.prototype.downloadRegions = function() {
		if (!this.regions.length || !this.regionOptions) {
			return;
		}

		const options = this.regionOptions;

		const headings = [
			'Region type',
			'Weighting',
			'Start',
			'End',
			'Length',
			'Minimum conservation',
			'Mean conservation',
			'Minimum coverage',
			'Maximum gap proportion',
			'Minimum entropy',
			'Mean entropy',
			'Consensus',
			'Conservation threshold',
			'Entropy threshold',
			'Coverage threshold',
			'Gap threshold',
			'Minimum region length'
		];

		const rows = [headings.join('\t')];
		const weighting = this.weighting === 'proteins'
			? 'distinct_proteins'
			: 'allele_definitions';
		this.regions.forEach(function(region) {
			rows.push([
				options.type,
				weighting,
				region.start,
				region.end,
				region.length,
				format(region.minConservation, 6),
				format(region.meanConservation, 6),
				format(region.minCoverage, 6),
				format(region.maxGaps, 6),
				format(region.minEntropy, 6),
				format(region.meanEntropy, 6),
				region.consensus,
				options.type === 'conserved'
					? options.minConservation
					: '',
				options.type === 'variable'
					? options.minEntropy
					: '',
				options.minCoverage,
				options.maxGaps,
				options.minLength
			].join('\t'));
		});

		const blob = new Blob(
			[rows.join('\n') + '\n'],
			{ type: 'text/plain;charset=utf-8' }
		);

		const url = URL.createObjectURL(blob);

		const link = document.createElement('a');

		link.href = url;
		link.download = 'locus_' + options.type +
			'_regions_' + weighting + '.txt';

		document.body.appendChild(link);
		link.click();
		link.remove();

		setTimeout(function() {
			URL.revokeObjectURL(url);
		}, 1000);
	};



	Landscape.prototype.bindControls = function() {
		const self = this;

		this.$root.find(
			'.variation_metric, .variation_window'
		).on('change', function() {
			self.renderChart();
		});

		this.$root.find('.variation_position').on(
			'change',
			function() {
				self.selectPosition(Number(this.value));
			}
		);

		this.$root.find('.variation_previous').on(
			'click',
			function() {
				self.selectPosition(
					self.selected - self.width
				);
			}
		);

		this.$root.find('.variation_next').on(
			'click',
			function() {
				self.selectPosition(
					self.selected + self.width
				);
			}
		);

		this.$root.find('.variation_map_width').on(
			'change',
			function() {
				self.width = Number(this.value);
				self.selectPosition(self.selected);
			}
		);

		this.$root.find('.variation_labels').on(
			'change',
			function() {
				self.renderMap();
			}
		);
		this.$root.find('.variation_weighting').on(
			'change',
			function() {
				self.setWeighting(this.value);
			}
		);
	};

	Landscape.prototype.renderChart = function() {
		const self = this;
		const metric = this.$root.find(
			'.variation_metric'
		).val();

		const width = Number(
			this.$root.find('.variation_window').val()
		);

		const config = metrics[metric];

		const values = smoothedValues(
			this.sites,
			metric,
			width
		).map(function(value) {
			return value === null
				? null
				: value * config.scale;
		});

		const positions = this.sites.map(function(site) {
			return site.position;
		});

		const max = metric === 'entropy'
			? (this.data.data_type === 'DNA' ? 2 : Math.log2(20))
			: config.scale;

		if (this.chart) {
			this.chart.destroy();
		}

		this.chart = bb.generate({
			bindto: this.$root.find('.variation_chart')[0],
			data: {
				x: 'position',
				columns: [
					['position'].concat(positions),
					['value'].concat(values)
				],
				names: {
					value: config.label
				},
				type: 'line'
			},
			axis: {
				x: {
					label: {
						text: 'Alignment position',
						position: 'outer-center'
					},
					tick: {
						format: function(value) {
							return Math.round(value);
						},
						count: Math.min(10, positions.length)
					},
					padding: {
						left: 0,
						right: 0
					}
				},
				y: {
					min: 0,
					max: max,
					padding: {
						top: 0,
						bottom: 0
					},
					label: {
						text: config.label,
						position: 'outer-middle'
					}
				}
			},
			point: {
				show: positions.length === 1
			},
			line: {
				connectNull: false
			},
			legend: {
				show: false
			},
			grid: {
				y: {
					show: true
				},
				x: {
					lines: [
						{
							value: self.selected,
							class: 'variation_selected_line'
						}
					]
				}
			},
			zoom: {
				enabled: positions.length > 1,
				type: 'drag',
				onzoomend: function(domain) {
					const centre = Math.round(
						(Number(domain[0]) +
							Number(domain[1])) / 2
					);

					self.selectPosition(centre);
				}
			},
			tooltip: {
				format: {
					title: function(value) {
						return 'Alignment position ' +
							Math.round(value);
					},
					value: function(value) {
						return format(value, 3);
					}
				}
			},
			color: {
				pattern: ['#428d9c']
			},
			size: {
				height: 300
			},
			transition: {
				duration: 0
			}
		});
		this.bindChartSelection();
	};



	Landscape.prototype.bindChartSelection = function() {
		const self = this;
		const $chart = this.$root.find('.variation_chart');
		let pointerStart = null;

		$chart.off('.variationSelection');

		$chart.on('pointerdown.variationSelection', function(event) {
			pointerStart = {
				x: event.clientX,
				y: event.clientY
			};
		});

		$chart.on('pointerup.variationSelection', function(event) {
			if (!pointerStart) {
				return;
			}

			const distance = Math.hypot(
				event.clientX - pointerStart.x,
				event.clientY - pointerStart.y
			);

			pointerStart = null;

			// Leave drag selection to Billboard.
			if (distance > 5) {
				return;
			}

			const plot = $chart.find('.bb-event-rects')[0];

			if (!plot) {
				return;
			}

			const bounds = plot.getBoundingClientRect();

			if (!bounds.width ||
				event.clientX < bounds.left ||
				event.clientX > bounds.right ||
				event.clientY < bounds.top ||
				event.clientY > bounds.bottom) {
				return;
			}

			const domain = self.chart.zoom();

			const fraction =
				(event.clientX - bounds.left) / bounds.width;

			const position =
				Number(domain[0]) +
				fraction * (Number(domain[1]) - Number(domain[0]));

			self.selectPosition(position);
		});

		$chart.on('pointercancel.variationSelection', function() {
			pointerStart = null;
		});
	};



	Landscape.prototype.selectPosition = function(position) {
		if (!Number.isFinite(position)) {
			position = this.selected;
		}

		this.selected = Math.max(
			1,
			Math.min(this.sites.length, Math.round(position))
		);

		const width = Math.min(
			this.width,
			this.sites.length
		);

		this.start = Math.max(
			1,
			Math.min(
				this.sites.length - width + 1,
				this.selected - Math.floor(width / 2)
			)
		);

		this.$root.find('.variation_position').val(
			this.selected
		);

		this.$root.find('.variation_previous').prop(
			'disabled',
			this.selected === 1
		);

		this.$root.find('.variation_next').prop(
			'disabled',
			this.selected === this.sites.length
		);

		if (this.chart) {
			this.chart.xgrids([
				{
					value: this.selected,
					class: 'variation_selected_line'
				}
			]);
		}

		this.renderMap();
		this.renderSelectedSite();
	};

	Landscape.prototype.renderLegend = function() {
		const self = this;
		const $legend = this.$root.find(
			'.variation_legend'
		).empty();

		const items = this.data.data_type === 'DNA'
			? [
				['A', 'A'],
				['C', 'C'],
				['G', 'G'],
				['T', 'T']
			]
			: [
				['A', 'Aliphatic'],
				['F', 'Aromatic'],
				['K', 'Basic'],
				['D', 'Acidic'],
				['S', 'Polar'],
				['C', 'Cysteine'],
				['G', 'Glycine'],
				['P', 'Proline'],
				['*', 'Stop']
			];

		items.push(['-', 'Gap']);
		items.push(['X', 'Ambiguous']);

		items.forEach(function(item) {
			const $key = $('<span>', {
				class: 'variation_legend_item'
			});

			$('<span>', {
				class: 'variation_colour_key'
			}).css(
				'background-color',
				colour(item[0], self.data.data_type)
			).appendTo($key);

			$key.append(document.createTextNode(item[1]));
			$legend.append($key);
		});
	};

	Landscape.prototype.renderMap = function() {
		const self = this;

		const end = Math.min(
			this.sites.length,
			this.start + this.width - 1
		);

		const visible = this.sites.slice(
			this.start - 1,
			end
		);

		const showLabels = this.$root.find(
			'.variation_labels'
		).prop('checked');

		const columnWidth = 24;
		const margin = 48;
		const chartTop = 52;
		const chartHeight = 120;
		const svgWidth = margin +
			visible.length * columnWidth + 8;

		const svg = svgElement('svg', {
			viewBox: '0 0 ' + svgWidth + ' 198',
			width: svgWidth,
			height: 198,
			role: 'group',
			'aria-label': 'Residue variation map'
		});

		[0, 50, 100].forEach(function(percent) {
			const y = chartTop +
				chartHeight * (1 - percent / 100);

			svg.appendChild(svgElement('text', {
				x: margin - 7,
				y: y + 4,
				'text-anchor': 'end',
				class: 'variation_axis_label'
			}, percent + '%'));
		});

		svg.appendChild(svgElement('text', {
			x: margin - 7,
			y: 34,
			'text-anchor': 'end',
			class: 'variation_axis_label'
		}, 'Major'));

		visible.forEach(function(site, i) {
			const x = margin + i * columnWidth;
			const residues = sortedResidues(site);
			const group = svgElement('g', {
				class: 'variation_column',
				tabindex: '0',
				role: 'button',
				'aria-pressed':
					String(site.position === self.selected),
				'aria-label':
					'Alignment position ' + site.position
			});

			if (site.position === self.selected) {
				group.appendChild(svgElement('rect', {
					x: x,
					y: 2,
					width: columnWidth,
					height: 192,
					rx: 3,
					class: 'variation_selected_column'
				}));
			}

			if (i === 0 || site.position % 5 === 0) {
				group.appendChild(svgElement('text', {
					x: x + columnWidth / 2,
					y: 13,
					'text-anchor': 'middle',
					class: 'variation_axis_label'
				}, site.position));
			}

			const major = site.consensus ||
				(site.gap_count === site.sequence_count
					? '-'
					: self.data.data_type === 'DNA'
						? 'N'
						: 'X');

			group.appendChild(svgElement('rect', {
				x: x + 2,
				y: 19,
				width: columnWidth - 4,
				height: 22,
				rx: 3,
				fill: colour(major, self.data.data_type),
				'fill-opacity': 0.2
			}));

			group.appendChild(svgElement('text', {
				x: x + columnWidth / 2,
				y: 34,
				'text-anchor': 'middle',
				class: 'variation_major_residue'
			}, major));

			let y = chartTop + chartHeight;

			residues.forEach(function(residue) {
				const count = site.counts[residue];
				const proportion =
					count / site.sequence_count;

				const height = chartHeight * proportion;
				y -= height;

				const rect = svgElement('rect', {
					x: x + 2,
					y: y,
					width: columnWidth - 4,
					height: height,
					fill: colour(
						residue,
						self.data.data_type
					)
				});

				rect.appendChild(svgElement('title', {},
					residue + ': ' + count + ' (' +
					format(proportion * 100, 2) + '%)'
				));

				group.appendChild(rect);

				if (showLabels && height >= 13) {
					group.appendChild(svgElement('text', {
						x: x + columnWidth / 2,
						y: y + height / 2 + 4,
						'text-anchor': 'middle',
						class: 'variation_residue_label'
					}, residue));
				}
			});

			if (residues.length > 1) {
				group.appendChild(svgElement('circle', {
					cx: x + columnWidth / 2,
					cy: 184,
					r: 2.5,
					class: 'variation_polymorphic_marker'
				}));
			}

			function select() {
				self.selectPosition(site.position);
			}

			group.addEventListener('click', select);

			group.addEventListener('keydown', function(event) {
				if (event.key === 'Enter' ||
					event.key === ' ') {
					event.preventDefault();
					select();

					const selected = self.$root.find(
						'.variation_column[aria-pressed="true"]'
					)[0];

					if (selected) {
						selected.focus();
					}
				}
			});

			svg.appendChild(group);
		});

		this.$root.find('.variation_region').text(
			'Alignment positions ' + this.start +
			'\u2013' + end + ' of ' + this.sites.length
		);

		this.$root.find('.variation_map').empty().append(svg);
	};

	Landscape.prototype.renderSelectedSite = function() {
		const self = this;
		const site = this.sites[this.selected - 1];
		if (this.inspection &&
			this.inspection.position !== site.position) {
			this.clearInspection();
		}

		this.$root.find('.variation_inspection_hint')
			.prop('hidden', !this.canInspect());

		this.$root.find('.variation_site_heading').text(
			'Alignment position ' + site.position
		);

		const $stats = this.$root.find(
			'.variation_site_stats'
		).empty();

		const items = [[
			this.weighting === 'proteins'
				? 'Distinct proteins'
				: 'Allele definitions',
			site.sequence_count
		],
		['Consensus', site.consensus || '\u2014'],
		['Valid residues', site.valid_count],
		['Entropy (bits)', format(site.entropy, 3)],
		['Conservation', percentage(site.conservation)],
		['Pairwise diversity', format(site.diversity, 3)],
		['Coverage', percentage(site.coverage)]
		];


		items.forEach(function(item) {
			const $item = $('<div>', {
				class: 'locus_variation_stat'
			});

			$('<span>', {
				class: 'locus_variation_stat_label'
			}).text(item[0]).appendTo($item);

			$('<strong>').text(item[1]).appendTo($item);

			$stats.append($item);
		});

		const $counts = this.$root.find(
			'.variation_site_counts'
		).empty();

		sortedResidues(site).forEach(function(residue) {
			const count = site.counts[residue];
			const proportion = count / site.sequence_count;
			const background = colour(
				residue,
				self.data.data_type
			);

			const $row = self.canInspect()
				? $('<button>', {
					type: 'button',
					class: 'variation_count_row variation_inspect_residue',
					'aria-label': 'Inspect residue ' + residue,
					'aria-pressed': String(
						self.inspection !== null &&
						self.inspection.residue === residue
					)
				})
				: $('<div>', {
					class: 'variation_count_row'
				});

			$('<span>', {
				class: 'variation_residue_badge'
			}).text(residue).css(
				'background-color',
				background
			).appendTo($row);

			const $track = $('<span>', {
				class: 'variation_count_track'
			}).appendTo($row);

			$('<span>', {
				class: 'variation_count_bar'
			}).css({
				width: proportion * 100 + '%',
				backgroundColor: background
			}).appendTo($track);

			$('<span>', {
				class: 'variation_count_value'
			}).text(
				count + ' (' +
				format(proportion * 100, 2) + '%)'
			).appendTo($row);
			if (self.canInspect()) {
				$row.on('click', function() {
					self.inspectResidue(residue, 0);
				});
			}
			$counts.append($row);
		});

		this.updateSiteLink(site);
	};

	Landscape.prototype.cancelInspectionRequests = function() {
		[
			'inspectionRequest',
			'profileRequest',
			'proteinRequest'
		].forEach(function(key) {
			const request = this[key];

			this[key] = null;

			if (request) {
				request.abort();
			}
		}, this);
	};

	Landscape.prototype.clearInspection = function() {
		this.inspection = null;
		this.cancelInspectionRequests();
		this.displayedIds = [];

		this.$root.find('.variation_site_inspection')
			.prop('hidden', true);

		this.$root.find(
			'.variation_inspection_members, ' +
			'.variation_inspection_navigation, ' +
			'.variation_protein_members, ' +
			'.variation_profile_results, ' +
			'.variation_copy_status'
		).empty();

		this.$root.find('.variation_protein_members')
			.prop('hidden', true);

		this.$root.find('.variation_inspect_residue')
			.attr('aria-pressed', 'false');
	};

	Landscape.prototype.bindInspectionControls = function() {
		const self = this;

		this.$root.find('.variation_inspection_copy')
			.on('click', function() {
				self.copyInspectionIds();
			});

		this.$root.find('.variation_inspection_profiles')
			.on('click', function() {
				self.loadSiteProfiles();
			});
	};

	Landscape.prototype.inspectResidue = function(residue, offset) {
		const self = this;

		if (!this.canInspect()) {
			return;
		}

		this.clearInspection();

		const state = {
			position: this.selected,
			residue: residue,
			offset: offset,
			limit: 50
		};

		this.inspection = state;

		this.$root.find('.variation_site_inspection')
			.prop('hidden', false);

		this.$root.find('.variation_inspection_heading').text(
			'Membership at position ' + state.position +
			': ' + residue
		);

		this.$root.find('.variation_inspection_status')
			.text('Retrieving matching sequences...');

		this.$root.find(
			'.variation_inspection_copy, ' +
			'.variation_inspection_profiles'
		).prop('disabled', true);

		this.$root.find('.variation_inspect_residue')
			.attr('aria-pressed', 'false')
			.filter(function() {
				return $(this).find('.variation_residue_badge')
					.text() === residue;
			}).attr('aria-pressed', 'true');

		const request = this.requestInspection('siteMembers', {
			pos: state.position,
			residue: state.residue,
			offset: state.offset,
			limit: state.limit
		});

		this.inspectionRequest = request;

		request.done(function(result) {
			if (self.inspection !== state ||
				self.inspectionRequest !== request) {
				return;
			}

			if (result.status !== 'ok') {
				self.$root.find('.variation_inspection_status')
					.text(result.message || 'Membership is unavailable.');
				return;
			}

			self.renderInspectionMembers(result);
		});

		request.fail(function(xhr, status) {
			if (status === 'abort' ||
				self.inspection !== state ||
				self.inspectionRequest !== request) {
				return;
			}

			self.$root.find('.variation_inspection_status')
				.text('Unable to retrieve matching sequences. Select the residue to retry.');
		});

		request.always(function() {
			if (self.inspectionRequest === request) {
				self.inspectionRequest = null;
			}
		});
	};

	Landscape.prototype.renderInspectionMembers = function(result) {
		const self = this;

		const $members = this.$root.find(
			'.variation_inspection_members'
		).empty();

		const translated = result.operation === 'translate';

		const description = translated
			? result.protein_count.toLocaleString() +
			' distinct protein(s), encoded by ' +
			result.allele_count.toLocaleString() +
			' allele definition(s).'
			: result.allele_count.toLocaleString() +
			' matching allele definition(s).';

		this.$root.find('.variation_inspection_status')
			.text(description);

		if (translated) {
			this.renderProteinGroupList($members, result.groups);
		} else {
			this.renderAlleleIds($members, result.allele_ids);
		}

		const $navigation = this.$root.find(
			'.variation_inspection_navigation'
		);

		this.renderInspectionPagination(
			$navigation,
			result,
			function(offset) {
				self.inspectResidue(
					self.inspection.residue, offset
				);
			}
		);

		this.$root.find('.variation_inspection_profiles')
			.prop('disabled', !result.allele_count);
	};

	Landscape.prototype.renderAlleleIds = function($container, ids) {
		const $grid = $('<div>', {
			class: 'variation_allele_grid'
		});

		ids.forEach(function(id) {
			$('<span>', {
				class: 'variation_allele_id'
			}).text(id).appendTo($grid);
		});

		$container.append($grid);

		this.displayedIds = ids.slice();

		this.$root.find('.variation_inspection_copy')
			.prop('disabled', !ids.length);
	};

	Landscape.prototype.renderProteinGroupList = function($container, groups) {
		const self = this;

		this.displayedIds = [];

		this.$root.find('.variation_inspection_copy')
			.prop('disabled', true);

		const $list = $('<div>', {
			class: 'variation_protein_group_list'
		});

		groups.forEach(function(group) {
			const $button = $('<button>', {
				type: 'button',
				class: 'variation_protein_group'
			});

			$('<strong>').text(group.id).appendTo($button);

			$('<span>').text(
				group.allele_count.toLocaleString() +
				' allele definition(s)'
			).appendTo($button);

			$button.on('click', function() {
				self.inspectProteinGroup(group.id, 0);
			});

			$list.append($button);
		});

		$container.append($list);
	};


	Landscape.prototype.renderInspectionPagination = function(
		$container, result, callback
	) {
		$container.empty();

		if (!result.total) {
			return;
		}

		const offset = result.offset;
		const limit = result.limit;
		const total = result.total;

		const $controls = $('<div>', {
			class: 'variation_inspection_pagination'
		});

		$('<button>', {
			type: 'button',
			disabled: offset === 0
		}).text('Previous').on('click', function() {
			callback(Math.max(0, offset - limit));
		}).appendTo($controls);

		const first = offset < total ? offset + 1 : 0;
		const last = Math.min(offset + limit, total);

		$('<span>').text(
			first.toLocaleString() + '\u2013' +
			last.toLocaleString() + ' of ' +
			total.toLocaleString()
		).appendTo($controls);

		$('<button>', {
			type: 'button',
			disabled: offset + limit >= total
		}).text('Next').on('click', function() {
			callback(offset + limit);
		}).appendTo($controls);

		$container.append($controls);
	};

	Landscape.prototype.inspectProteinGroup = function(groupId, offset) {
		const self = this;
		const state = this.inspection;

		if (!state) {
			return;
		}

		if (this.proteinRequest) {
			const previous = this.proteinRequest;
			this.proteinRequest = null;
			previous.abort();
		}

		this.displayedIds = [];

		this.$root.find('.variation_inspection_copy')
			.prop('disabled', true);

		const $panel = this.$root.find(
			'.variation_protein_members'
		).empty().prop('hidden', false);

		$('<h4>').text(groupId + ' allele membership')
			.appendTo($panel);

		const $status = $('<p>', {
			role: 'status'
		}).text('Retrieving allele identifiers...')
			.appendTo($panel);

		const request = this.requestInspection('proteinMembers', {
			group_id: groupId,
			offset: offset,
			limit: 50
		});

		this.proteinRequest = request;

		request.done(function(result) {
			if (self.inspection !== state ||
				self.proteinRequest !== request) {
				return;
			}

			if (result.status !== 'ok') {
				$status.text(
					result.message || 'Protein membership is unavailable.'
				);
				return;
			}

			$status.text(
				result.allele_count.toLocaleString() +
				' constituent allele definition(s).'
			);

			const $members = $('<div>').appendTo($panel);

			self.renderAlleleIds(
				$members, result.allele_ids
			);

			const $navigation = $('<div>').appendTo($panel);

			self.renderInspectionPagination(
				$navigation,
				result,
				function(nextOffset) {
					self.inspectProteinGroup(groupId, nextOffset);
				}
			);
		});

		request.fail(function(xhr, status) {
			if (status !== 'abort' &&
				self.inspection === state &&
				self.proteinRequest === request) {
				$status.text('Unable to retrieve protein membership.');
			}
		});

		request.always(function() {
			if (self.proteinRequest === request) {
				self.proteinRequest = null;
			}
		});
	};


	Landscape.prototype.copyInspectionIds = function() {
		const $status = this.$root.find('.variation_copy_status');

		if (!this.displayedIds.length) {
			return;
		}

		const text = this.displayedIds.join('\n');

		if (!navigator.clipboard ||
			!navigator.clipboard.writeText) {
			$status.text(
				'Clipboard access is unavailable. Select and copy the displayed identifiers manually.'
			);
			return;
		}

		const count = this.displayedIds.length;

		navigator.clipboard.writeText(text).then(function() {
			$status.text(count + ' allele identifier(s) copied.');
		}, function() {
			$status.text('Unable to access the clipboard.');
		});
	};


	Landscape.prototype.loadSiteProfiles = function() {
		const self = this;
		const state = this.inspection;

		if (!state || this.profileRequest) {
			return;
		}

		const $button = this.$root.find(
			'.variation_inspection_profiles'
		);

		const $results = this.$root.find(
			'.variation_profile_results'
		).empty();

		$button.prop('disabled', true);

		$('<p>', {
			role: 'status'
		}).text('Calculating scheme-profile counts...')
			.appendTo($results);

		const request = this.requestInspection('siteProfiles', {
			pos: state.position,
			residue: state.residue
		});

		this.profileRequest = request;

		request.done(function(result) {
			if (self.inspection !== state ||
				self.profileRequest !== request) {
				return;
			}

			if (result.status !== 'ok') {
				$results.text(
					result.message || 'Profile counts are unavailable.'
				);
				return;
			}

			self.renderSiteProfiles($results, result.profiles);
		});

		request.fail(function(xhr, status) {
			if (status !== 'abort' &&
				self.inspection === state &&
				self.profileRequest === request) {
				$results.text('Unable to calculate scheme-profile counts.');
			}
		});

		request.always(function() {
			if (self.profileRequest === request) {
				self.profileRequest = null;
				$button.prop('disabled', false);
			}
		});
	};


	Landscape.prototype.renderSiteProfiles = function($container, profiles) {
		$container.empty();

		$('<h4>').text('Scheme profiles').appendTo($container);

		if (!profiles.length) {
			$('<p>').text(
				'No applicable schemes with defined profiles were found.'
			).appendTo($container);
			return;
		}

		const $table = $('<table>', {
			class: 'resultstable'
		});

		const $head = $('<tr>').appendTo(
			$('<thead>').appendTo($table)
		);

		[
			'Scheme',
			'Matching profiles',
			'Total profiles',
			'Percentage'
		].forEach(function(label) {
			$('<th>').text(label).appendTo($head);
		});

		const $body = $('<tbody>').appendTo($table);

		profiles.forEach(function(profile, index) {
			const $row = $('<tr>', {
				class: index % 2 ? 'td2' : 'td1'
			});

			[
				profile.name,
				profile.matching.toLocaleString(),
				profile.total.toLocaleString(),
				percentage(profile.proportion)
			].forEach(function(value) {
				$('<td>').text(value).appendTo($row);
			});

			$body.append($row);
		});

		$container.append($table);

		$('<p>', {
			class: 'comment'
		}).text(
			'Percentages are calculated from all defined profiles ' +
			'in each scheme, not isolate frequencies.'
		).appendTo($container);
	};


	Landscape.prototype.renderWeightedSummary = function() {
		const summaries = this.data.summaries;

		if (!summaries) {
			return;
		}

		const summary = summaries[this.weighting];

		if (!summary) {
			return;
		}

		const proteinWeighted = this.weighting === 'proteins';

		const description = proteinWeighted
			? 'Each distinct non-empty protein sequence contributes equally.'
			: 'Each nucleotide allele definition with a non-empty translation contributes equally.';

		this.$root.find('.variation_weighting_description').text(
			description +
			' These statistics do not represent isolate frequencies.'
		);

		const items = [
			[
				proteinWeighted
					? 'Distinct proteins'
					: 'Allele definitions represented',
				summary.sequence_count
			],
			[
				'Alignment positions',
				summary.alignment_length
			],
			[
				'Substitution-polymorphic',
				summary.substitution_polymorphic
			],
			[
				'Fully conserved',
				summary.fully_conserved
			],
			[
				'Positions with gaps',
				summary.positions_with_gaps
			],
			[
				'Positions with ambiguity',
				summary.positions_with_ambiguity
			],
			[
				'Positions with stops',
				summary.positions_with_stops
			],
			[
				'Positions without valid data',
				summary.positions_without_valid_data
			],
			[
				'Mean entropy (bits)',
				format(summary.mean_entropy, 3)
			],
			[
				'Mean pairwise diversity',
				format(summary.mean_diversity, 3)
			]
		];

		const $summary = this.$root.find(
			'.variation_weighted_summary'
		).empty();

		items.forEach(function(item) {
			const $item = $('<div>', {
				class: 'locus_variation_stat'
			});

			$('<span>', {
				class: 'locus_variation_stat_label'
			}).text(item[0]).appendTo($item);

			$('<strong>').text(item[1]).appendTo($item);

			$summary.append($item);
		});
	};

	Landscape.prototype.updateSiteLink = function(site) {
		const resource = this.data.resource;
		const $link = this.$root.find('.variation_site_link');

		if (!this.canInspect() ||
			resource.operation === 'translate') {
			$link.prop('hidden', true);
			return;
		}

		const params = Object.assign({}, resource, {
			function: 'siteExplorer',
			pos: site.position
		});

		$link.attr(
			'href',
			this.data.script + '?' + $.param(params)
		).prop('hidden', false);
	};

	Landscape.prototype.setWeighting = function(weighting) {
		if (!Object.prototype.hasOwnProperty.call(
			this.datasets, weighting
		)) {
			return;
		}

		if (weighting === this.weighting) {
			return;
		}

		const selected = this.selected;
		const domain = this.chart
			? this.chart.zoom()
			: null;

		this.weighting = weighting;
		this.sites = this.datasets[weighting];

		this.renderWeightedSummary();
		this.renderChart();

		if (domain && domain.length === 2 &&
			this.sites.length > 1) {
			this.chart.zoom(domain);
		}

		this.selectPosition(selected);

		if (this.$root.find('.variation_region_finder').length) {
			this.updateRegions();
		}
	};

	function percentage(value) {
		return value === null || value === undefined
			? '\u2014'
			: format(value * 100, 2) + '%';
	}



	function initialise() {
		$('.locus_variation_landscape').each(function() {
			if ($.data(this, 'variationLandscape')) {
				return;
			}

			try {
				const landscape = new Landscape(this);
				$.data(this, 'variationLandscape', landscape);
			} catch (error) {
				console.error(
					'Unable to initialise variation landscape',
					error
				);

				$(this).find('.variation_chart').text(
					'The variation visualisation could not be loaded.'
				);
			}
		});
	}

	return {
		initialise: initialise
	};
}());
