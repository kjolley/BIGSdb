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

	function Landscape(root) {
		this.root = root;
		this.$root = $(root);

		this.data = JSON.parse(
			this.$root.find('.variation_data').text()
		);

		this.sites = this.data.sites;
		this.selected = 1;
		this.start = 1;
		this.width = 25;
		this.chart = null;

		this.bindControls();
		this.renderLegend();
		this.renderChart();
		this.selectPosition(1);
	}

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

		this.$root.find('.variation_site_heading').text(
			'Alignment position ' + site.position
		);

		const $stats = this.$root.find(
			'.variation_site_stats'
		).empty();

		const items = [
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

			const $row = $('<div>', {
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

			$counts.append($row);
		});

		this.updateSiteLink(site);
	};

	function percentage(value) {
		return value === null || value === undefined
			? '\u2014'
			: format(value * 100, 2) + '%';
	}

	Landscape.prototype.updateSiteLink = function(site) {
		const resource = this.data.resource;
		const $link = this.$root.find('.variation_site_link');

		if (!resource ||
			(!resource.job_id && !resource.resource_id)) {
			$link.prop('hidden', true);
			return;
		}

		const params = Object.assign({}, resource, {
			pos: site.position
		});

		$link.attr(
			'href',
			this.data.script + '?' + $.param(params)
		).prop('hidden', false);
	};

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
