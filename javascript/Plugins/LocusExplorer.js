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

    const proteinPropertyLegend = [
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
        this.sequenceRequest = null;
        this.sequenceRequestKey = null;
        this.sequenceCache = new Map();
        this.sequenceResult = null;
        this.sequenceResultKey = null;
        this.sequenceOffset = 0;
        this.sequenceFilter = null;
        this.sequenceSelectionMode = 'all';
        this.sequenceCustomIds = [];
        this.sequenceProteinRequest = null;
        this.groupMembershipActionRequest = null;
        this.profileMembersRequest = null;
        this.matchingAllelesRequest = null;
        this.bindControls();
        this.initialiseSequenceExplorer();
        this.bindInspectionControls();
        this.renderLegend();
        this.renderChart();
        this.selectPosition(1);
        this.initialiseRegionFinder();
        this.renderWeightedSummary();
    }

    Landscape.prototype.loadProfileMembers = function(schemeId, offset) {
        const self = this;
        const state = this.inspection;

        if (!state || this.data.dbtype !== 'sequences') {
            return;
        }

        if (this.profileMembersRequest) {
            const previous = this.profileMembersRequest;
            this.profileMembersRequest = null;
            previous.abort();
        }

        const $panel = this.$root.find(
            '.variation_profile_members'
        );

        const sameScheme = !$panel.prop('hidden') &&
            $panel.data('schemeId') === schemeId;

        $panel.prop('hidden', false)
            .data('schemeId', schemeId);

        if (!sameScheme) {
            $panel.empty();

            $('<h4>', {
                class: 'profile_members_heading'
            }).text('Matching profiles').appendTo($panel);

            $('<p>', {
                class: 'profile_members_status',
                role: 'status'
            }).appendTo($panel);

            $('<div>', {
                class: 'profile_members_ids'
            }).appendTo($panel);

            $('<div>', {
                class: 'profile_members_navigation'
            }).appendTo($panel);
        }

        const $status = $panel.find('.profile_members_status');
        const $members = $panel.find('.profile_members_ids');
        const $navigation = $panel.find('.profile_members_navigation');

        $status.text('Retrieving matching profiles...');

        $members.addClass('le_updating')
            .attr('aria-busy', 'true')
            .prop('inert', true);

        $navigation.find('button').prop('disabled', true);

        function showError(message) {
            $status.text(message);
            $members.empty();
            $navigation.empty();
        }

        const request = this.requestInspection(
            'siteProfileMembers', {
            pos: state.position,
            residue: state.residue,
            scheme_id: schemeId,
            offset: offset,
            limit: 50
        }
        );

        this.profileMembersRequest = request;

        request.done(function(result) {
            if (self.inspection !== state ||
                self.profileMembersRequest !== request) {
                return;
            }

            if (result.status !== 'ok') {
                showError(
                    result.message ||
                    'Profile membership is unavailable.'
                );
                return;
            }

            $panel.find('.profile_members_heading').text(
                result.name + ' — ' + result.primary_key
            );

            $status.text(
                result.total.toLocaleString() +
                ' matching profile(s).'
            );

            self.renderNomenclatureIds(
                $members.empty(),
                result.profile_ids,
                function(id) {
                    return self.createProfileLink(
                        result.scheme_id, id
                    );
                }
            );

            self.renderInspectionPagination(
                $navigation,
                result,
                function(nextOffset) {
                    self.loadProfileMembers(
                        schemeId, nextOffset
                    );
                }
            );
        });

        request.fail(function(xhr, status) {
            if (status !== 'abort' &&
                self.inspection === state &&
                self.profileMembersRequest === request) {
                showError('Unable to retrieve matching profiles.');
            }
        });

        request.always(function() {
            if (self.profileMembersRequest === request) {
                self.profileMembersRequest = null;

                $members.removeClass('le_updating')
                    .attr('aria-busy', 'false')
                    .prop('inert', false);
            }
        });
    };

    Landscape.prototype.canInspect = function() {
        const resource = this.data.resource;

        return Boolean(
            this.data.inspection_enabled !== false &&
            resource &&
            (resource.job_id || resource.resource_id)
        );
    };

    Landscape.prototype.isIsolateDataset = function() {
        return this.data.dbtype === 'isolates';
    };

    Landscape.prototype.getWeightingLabel = function() {
        if (this.data.dbtype === 'isolates') {
            if (this.data.weighting === 'distinct_proteins') {
                return 'Distinct proteins';
            }

            if (this.data.weighting === 'distinct_sequences') {
                return this.data.operation === 'translate'
                    ? 'Distinct nucleotide sequences'
                    : 'Distinct sequences';
            }

            return 'Allele occurrences';
        }

        return this.weighting === 'proteins'
            ? 'Distinct proteins'
            : 'Allele definitions';
    };

    Landscape.prototype.getWeightingIdentifier = function() {
        if (this.data.dbtype === 'isolates') {
            if (this.data.weighting === 'distinct_proteins') {
                return 'distinct_proteins';
            }

            if (this.data.weighting === 'distinct_sequences') {
                return 'distinct_sequences';
            }

            return 'occurrences';
        }

        return this.weighting === 'proteins'
            ? 'distinct_proteins'
            : 'allele_definitions';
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
            method: parameters.sequence_ids !== undefined
                ? 'POST'
                : 'GET',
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
                class: 'smallbutton le_button le_compact_button',
                title: 'View alignment region',
                'aria-label': 'View positions ' +
                    region.start + ' to ' + region.end
            });

            $('<span>', {
                class: 'fas fa-search',
                'aria-hidden': 'true'
            }).appendTo($button);

            $button.append(document.createTextNode('View'));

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
        const weighting = this.getWeightingIdentifier();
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
        this.updateSequenceFilterControl();
        this.updateSequenceExplorer();
    };

    Landscape.prototype.navigateSequenceRegion = function(direction) {
        const width = Number(
            this.$root.find('.sequence_width').val()
        );

        this.selectSequencePosition(
            this.selected + direction * width
        );
    };

    Landscape.prototype.selectSequencePosition = function(position) {
        const navigation = this.$root.find(
            '.sequence_navigation'
        )[0];

        const top = navigation
            ? navigation.getBoundingClientRect().top
            : null;

        this.selectPosition(position);

        if (navigation && top !== null) {
            const difference =
                navigation.getBoundingClientRect().top - top;

            if (difference) {
                window.scrollBy({
                    top: difference,
                    behavior: 'instant'
                });
            }
        }
    };

    Landscape.prototype.getSequenceWindow = function() {
        const requestedWidth = Number(
            this.$root.find('.sequence_width').val()
        );

        const width = Math.min(
            requestedWidth,
            this.sites.length
        );

        const start = Math.max(
            1,
            Math.min(
                this.sites.length - width + 1,
                this.selected - Math.floor(width / 2)
            )
        );

        return {
            start: start,
            end: start + width - 1,
            width: width
        };
    };

    Landscape.prototype.isCustomSequenceMode = function(mode) {
        return mode === 'alleles' || mode === 'proteins';
    };

    Landscape.prototype.updateSequenceFilterControl = function() {
        const $filter = this.$root.find('.sequence_filter');

        if (!$filter.length) {
            return;
        }

        const mode = this.sequenceSelectionMode;
        const active = this.inspection ||
            (mode === 'site' ? this.sequenceFilter : null);
        const custom = this.isCustomSequenceMode(mode);

        const $option = $filter.find('option[value="site"]');

        $option.prop('disabled', !active);

        $option.text(
            active
                ? 'Position ' + active.position +
                ' = ' + active.residue
                : 'Selected residue group'
        );

        $filter.val(mode);

        this.$root.find('.sequence_custom_selection')
            .prop('hidden', !custom);

        const labels = {
            alleles: 'Allele identifiers',
            proteins: 'Protein group identifiers',
            sequences: 'Sequence group identifiers'
        };

        this.$root.find('.sequence_selection_label > span')
            .text(labels[mode] || 'Allele identifiers');

        const $description = this.$root.find(
            '.sequence_filter_description'
        );

        if (mode === 'site' && this.sequenceFilter) {
            $description.text(
                'Showing sequences containing ' +
                this.sequenceFilter.residue +
                ' at alignment position ' +
                this.sequenceFilter.position +
                '. This filter remains fixed during navigation.'
            ).prop('hidden', false);
        } else if (custom && this.sequenceCustomIds.length) {
            $description.text(
                'Showing records matching ' +
                this.sequenceCustomIds.length.toLocaleString() +
                ' selected identifiers in the current alignment.'
            ).prop('hidden', false);
        } else {
            $description.empty().prop('hidden', true);
        }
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
            : proteinPropertyLegend.slice();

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
                    residue + ': ' + count.toLocaleString() + ' (' +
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
            this.getWeightingLabel(),
            site.sequence_count.toLocaleString()
        ],
        ['Consensus', site.consensus || '\u2014'],
        ['Valid residues', site.valid_count.toLocaleString()],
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
                count.toLocaleString() + ' (' +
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
            'proteinRequest',
            'profileMembersRequest'
        ].forEach(function(key) {
            const request = this[key];

            this[key] = null;

            if (request) {
                request.abort();
            }
        }, this);

        this.cancelMatchingAlleleRequest();
    };

    Landscape.prototype.clearInspection = function() {
        this.inspection = null;
        this.cancelInspectionRequests();
        this.displayedIds = [];
        this.$root.find('.variation_site_inspection')
            .prop('open', false)
            .prop('hidden', true);

        this.$root.find(
            '.variation_inspection_members, ' +
            '.variation_inspection_navigation, ' +
            '.variation_protein_members, ' +
            '.variation_profile_results, ' +
            '.variation_isolate_metrics, ' +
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
        this.$root.find('.variation_inspection_sequences')
            .on('click', function() {
                self.showMatchingSequences();
            });
        this.$root.find('.variation_copy_all')
            .on('click', function() {
                self.performSiteAlleleAction('copy');
            });

        this.$root.find('.variation_analyse_alleles')
            .on('click', function() {
                self.performSiteAlleleAction('analyse');
            });
        this.$root.find('.variation_membership_type')
            .on('change', function() {
                if (self.inspection) {
                    self.inspectResidue(
                        self.inspection.residue, 0
                    );
                }
            });
        this.$root.find('.variation_copy_all_members')
            .on('click', function() {
                self.performSiteMembershipAction('copy');
            });

        this.$root.find('.variation_analyse_isolates')
            .on('click', function() {
                self.performSiteMembershipAction('analyse');
            });
    };

    Landscape.prototype.inspectResidue = function(residue, offset) {
        const self = this;

        if (!this.canInspect()) {
            return;
        }

        const $inspectionPanel = this.$root.find(
            '.variation_site_inspection'
        );

        const wasOpen = $inspectionPanel.prop('open');
        const sameSite = this.inspection &&
            this.inspection.position === this.selected &&
            this.inspection.residue === residue;

        if (sameSite) {
            this.cancelInspectionRequests();
            this.displayedIds = [];

            this.$root.find('.variation_protein_members')
                .empty().prop('hidden', true);

            this.$root.find('.variation_copy_status').empty();
        } else {
            this.clearInspection();
        }

        const state = {
            position: this.selected,
            residue: residue,
            offset: offset,
            limit: 50
        };

        this.inspection = state;
        if (this.sequenceSelectionMode === 'site' &&
            (!this.sequenceFilter ||
                this.sequenceFilter.position !== state.position ||
                this.sequenceFilter.residue !== state.residue)) {
            this.sequenceFilter = {
                position: state.position,
                residue: state.residue
            };

            this.sequenceOffset = 0;
        }

        this.updateSequenceFilterControl();
        this.updateSequenceExplorer();

        $inspectionPanel
            .prop('hidden', false)
            .prop('open', wasOpen);

        this.$root.find('.variation_inspection_heading').text(
            'Membership at position ' + state.position +
            ': ' + residue
        );

        this.$root.find('.variation_inspection_status')
            .text(sameSite
                ? 'Updating membership...'
                : 'Retrieving matching sequences...');


        this.$root.find('.variation_inspect_residue')
            .attr('aria-pressed', 'false')
            .filter(function() {
                return $(this).find('.variation_residue_badge')
                    .text() === residue;
            }).attr('aria-pressed', 'true');

        const $members = this.$root.find(
            '.variation_inspection_members'
        );

        $members.addClass('le_updating')
            .attr('aria-busy', 'true')
            .prop('inert', true);

        this.$root.find(
            '.variation_inspection_copy, ' +
            '.variation_inspection_profiles, ' +
            '.variation_copy_all_members, ' +
            '.variation_inspection_sequences, ' +
            '.variation_analyse_isolates'
        ).prop('disabled', true);
        const parameters = {
            pos: state.position,
            residue: state.residue,
            offset: state.offset,
            limit: state.limit
        };

        if (this.isIsolateDataset()) {
            parameters.membership_type = this.$root
                .find('.variation_membership_type').val() || 'isolates';
        }

        const request = this.requestInspection(
            'siteMembers', parameters
        );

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
            $members.empty();

            self.$root.find('.variation_inspection_navigation')
                .empty();
        });

        request.always(function() {
            if (self.inspectionRequest === request) {
                self.inspectionRequest = null;
                $members.removeClass('le_updating')
                    .attr('aria-busy', 'false')
                    .prop('inert', false);
            }
        });
    };

    Landscape.prototype.renderInspectionMembers = function(result) {

        if (result.dataset_type === 'isolate_sequences') {
            this.renderIsolateMembership(result);
            return;
        }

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
        this.$root.find('.variation_inspection_sequences')
            .prop('disabled', !result.total);

        this.updateSequenceFilterControl();
    };


    Landscape.prototype.renderIsolateMembershipMetrics = function(result) {
        const $container = this.$root
            .find('.variation_isolate_metrics').empty();

        const $metrics = $('<div>', {
            class: 'locus_explorer_metrics'
        }).appendTo($container);

        const translated = result.operation === 'translate';

        const items = [
            ['Matching isolates', result.isolate_count],
            ['Allele occurrences', result.occurrence_count],
            ['Distinct alleles', result.allele_count],
            [
                translated
                    ? 'Distinct nucleotide sequences'
                    : 'Distinct sequences',
                result.sequence_count
            ]
        ];

        if (translated) {
            items.push([
                'Distinct proteins',
                result.protein_count
            ]);
        }

        items.forEach(function(item) {
            const $metric = $('<div>', {
                class: 'locus_explorer_metric'
            }).appendTo($metrics);

            $('<div>', {
                class: 'locus_explorer_metric_label'
            }).text(item[0]).appendTo($metric);

            $('<div>', {
                class: 'locus_explorer_metric_value'
            }).text(
                Number(item[1]).toLocaleString()
            ).appendTo($metric);
        });
    };

    Landscape.prototype.renderIsolateMembership = function(result) {
        const self = this;

        const $members = this.$root.find(
            '.variation_inspection_members'
        ).empty();

        const isolates = result.membership_type === 'isolates';
        const unit = isolates ? 'isolate' : 'allele';

        this.renderIsolateMembershipMetrics(result);

        this.$root.find('.variation_inspection_status')
            .text(
                result.total.toLocaleString() +
                ' matching ' + unit + ' identifier(s).'
            );

        this.renderNomenclatureIds(
            $members,
            result.ids,
            function(id) {
                return isolates
                    ? self.createIsolateLink(id)
                    : self.createAlleleLink(id);
            }
        );

        const $copyAll = this.$root.find(
            '.variation_copy_all_members'
        );

        $copyAll.find('.variation_copy_all_label')
            .text('Copy all matching ' + unit + ' IDs');

        $copyAll.attr(
            'title',
            'Copy all ' + result.total.toLocaleString() +
            ' matching ' + unit + ' identifiers'
        ).prop('disabled', !result.total);

        this.$root.find('.variation_analyse_isolates')
            .attr(
                'title',
                'Analyse ' + result.isolate_count.toLocaleString() +
                ' matching isolates'
            )
            .prop('disabled', !result.isolate_count);

        this.displayedIds = result.ids.slice();

        const $copy = this.$root.find(
            '.variation_inspection_copy'
        );

        $copy.find('.variation_copy_label')
            .text('Copy displayed ' + unit + ' IDs');

        $copy.attr(
            'title',
            'Copy ' + result.ids.length.toLocaleString() +
            ' displayed ' + unit + ' identifiers'
        ).prop('disabled', !result.ids.length);

        this.$root.find('.variation_copy_status').empty();

        this.renderInspectionPagination(
            this.$root.find('.variation_inspection_navigation'),
            result,
            function(offset) {
                self.inspectResidue(
                    self.inspection.residue, offset
                );
            }
        );
        this.$root.find('.variation_inspection_sequences')
            .prop('disabled', !result.total);

        this.updateSequenceFilterControl();
    };



    Landscape.prototype.showMatchingSequences = function() {
        if (!this.inspection) {
            return;
        }

        this.sequenceFilter = {
            position: this.inspection.position,
            residue: this.inspection.residue
        };
        this.sequenceSelectionMode = 'site';
        this.sequenceCustomIds = [];

        this.sequenceOffset = 0;

        const $viewer = this.$root.find(
            '.variation_sequence_explorer'
        );

        this.updateSequenceFilterControl();

        $viewer.prop('open', true);

        this.updateSequenceExplorer();

        if ($viewer[0]) {
            $viewer[0].scrollIntoView({
                block: 'nearest'
            });
        }
    };

    Landscape.prototype.cancelSequenceRequest = function() {
        const request = this.sequenceRequest;

        this.sequenceRequest = null;
        this.sequenceRequestKey = null;

        if (request) {
            request.abort();
        }
        this.clearSequenceLoading();
    };

    Landscape.prototype.showSequenceError = function(message) {
        this.clearSequenceLoading();
        this.sequenceResult = null;
        this.sequenceResultKey = null;
        this.$root.find(
            '.sequence_alignment_view, .sequence_row_navigation'
        ).empty();
        this.$root.find('.sequence_coordinates').empty();
        this.$root.find('.sequence_status').text(message);
    };

    Landscape.prototype.renderAlleleIds = function($container, ids) {
        const self = this;

        this.renderNomenclatureIds(
            $container,
            ids,
            function(id) {
                return self.createAlleleLink(id);
            }
        );

        this.displayedIds = ids.slice();
        const $copy = this.$root.find(
            '.variation_inspection_copy'
        );

        $copy.attr(
            'title',
            'Copy ' + ids.length.toLocaleString() +
            ' displayed allele identifiers'
        );

        this.$root.find('.variation_inspection_copy')
            .prop('disabled', !ids.length);
    };

    Landscape.prototype.updateSequenceExplorer = function() {
        const $viewer = this.$root.find(
            '.variation_sequence_explorer'
        );

        if (!$viewer.length ||
            !$viewer.prop('open') ||
            !this.canInspect()) {
            return;
        }

        const window = this.getSequenceWindow();

        const limit = Number(
            $viewer.find('.sequence_rows').val()
        );

        $viewer.find('.sequence_position').val(this.selected);

        $viewer.find('.sequence_previous')
            .prop('disabled', this.selected === 1);

        $viewer.find('.sequence_next')
            .prop('disabled', this.selected === this.sites.length);

        const parameters = {
            start: window.start,
            width: window.width,
            offset: this.sequenceOffset,
            limit: limit
        };
        const $sort = $viewer.find('.sequence_sort');

        if ($sort.length) {
            parameters.sequence_sort = $sort.val();
        }

        const mode = this.sequenceSelectionMode;

        if (mode === 'site' && this.sequenceFilter) {
            parameters.pos = this.sequenceFilter.position;
            parameters.residue = this.sequenceFilter.residue;
        }

        if (this.isCustomSequenceMode(mode)) {
            if (!this.sequenceCustomIds.length) {
                return;
            }

            parameters.selection_mode = mode;
            parameters.sequence_ids = this.sequenceCustomIds.join('\n');
        }

        this.loadSequenceWindow(parameters);
    };

    Landscape.prototype.loadProteinSequence = function(groupId) {
        this.setSequenceSelectionMode('proteins');

        this.$root.find('.sequence_selection_ids')
            .val(groupId);

        const $viewer = this.$root.find(
            '.variation_sequence_explorer'
        );

        $viewer.prop('open', true);

        this.loadSelectedSequenceIds();

        if ($viewer[0]) {
            $viewer[0].scrollIntoView({
                block: 'start'
            });
        }
    };

    Landscape.prototype.loadSequenceWindow = function(parameters) {
        const self = this;
        const key = JSON.stringify(parameters);

        if (this.sequenceRequestKey === key) {
            return;
        }

        this.cancelSequenceRequest();

        if (this.sequenceResultKey === key &&
            this.sequenceResult) {
            this.renderSequenceResult(this.sequenceResult);
            return;
        }

        if (this.sequenceCache.has(key)) {
            const result = this.sequenceCache.get(key);

            this.sequenceCache.delete(key);
            this.sequenceCache.set(key, result);

            this.sequenceResult = result;
            this.sequenceResultKey = key;

            this.renderSequenceResult(result);
            return;
        }

        const $view = this.$root.find(
            '.sequence_alignment_view'
        );

        $view.addClass('le_updating')
            .attr('aria-busy', 'true')
            .prop('inert', true);

        this.$root.find('.sequence_row_navigation button')
            .prop('disabled', true);

        this.$root.find('.sequence_status').text(
            this.sequenceResult
                ? 'Updating aligned sequences...'
                : 'Retrieving aligned sequences...'
        );

        const request = this.requestInspection(
            'sequenceWindow', parameters
        );

        this.sequenceRequest = request;
        this.sequenceRequestKey = key;

        request.done(function(result) {
            if (self.sequenceRequest !== request) {
                return;
            }

            if (result.status !== 'ok') {
                self.showSequenceError(
                    result.message || 'Sequence alignment is unavailable.'
                );
                return;
            }

            self.cacheSequenceWindow(key, result);
            self.sequenceResult = result;
            self.sequenceResultKey = key;
            self.renderSequenceResult(result);
        });

        request.fail(function(xhr, status) {
            if (status !== 'abort' &&
                self.sequenceRequest === request) {
                self.showSequenceError(
                    'Unable to retrieve aligned sequences. ' +
                    'Change the position or reopen Sequence Explorer to retry.'
                );
            }
        });

        request.always(function() {
            if (self.sequenceRequest === request) {
                self.sequenceRequest = null;
                self.sequenceRequestKey = null;
            }
        });
    };

    Landscape.prototype.clearSequenceLoading = function() {
        this.$root.find('.sequence_alignment_view')
            .removeClass('le_updating')
            .attr('aria-busy', 'false')
            .prop('inert', false);
    };

    Landscape.prototype.cacheSequenceWindow = function(key, result) {
        const maxEntries = 12;

        this.sequenceCache.delete(key);
        this.sequenceCache.set(key, result);

        while (this.sequenceCache.size > maxEntries) {
            const oldest = this.sequenceCache.keys().next().value;
            this.sequenceCache.delete(oldest);
        }
    };

    Landscape.prototype.getSequenceConsensus = function(result) {
        const unknown = this.data.data_type === 'DNA'
            ? 'N'
            : 'X';

        return this.sites.slice(
            result.start - 1,
            result.end
        ).map(function(site) {
            if (site.gap_count === site.sequence_count) {
                return '-';
            }

            return site.consensus || unknown;
        });
    };

    Landscape.prototype.renderSequenceResult = function(result) {
        this.clearSequenceLoading();
        const self = this;
        const translated = result.operation === 'translate';
        const label = translated
            ? 'distinct proteins'
            : 'allele definitions';

        this.$root.find('.sequence_status').text(
            result.total_records.toLocaleString() + ' ' +
            label + ' matching the current selection.'
        );

        this.$root.find('.sequence_coordinates').text(
            'Positions ' + result.start + '\u2013' +
            result.end + ' of ' + result.alignment_length
        );

        this.renderSequenceAlignment(result);

        this.renderInspectionPagination(
            this.$root.find('.sequence_row_navigation'),
            {
                total: result.total_records,
                offset: result.offset,
                limit: result.limit
            },
            function(offset) {
                self.sequenceOffset = offset;
                self.updateSequenceExplorer();
            }
        );

        const $selectionStatus = this.$root.find(
            '.sequence_selection_status'
        );

        if (Array.isArray(result.missing_ids)) {
            const missing = result.missing_ids;

            $selectionStatus.empty();

            if (missing.length) {
                $('<p>').text(
                    missing.length.toLocaleString() +
                    ' requested identifier(s) are not represented ' +
                    'in the current alignment.'
                ).appendTo($selectionStatus);

                $('<span>', {
                    class: 'sequence_missing_ids'
                }).text(missing.join(', ')).appendTo($selectionStatus);
            } else {
                $selectionStatus.text(
                    'All requested identifiers are represented.'
                );
            }
        }

    };

    Landscape.prototype.renderSequenceAlignment = function(result) {
        const $container = this.$root.find(
            '.sequence_alignment_view'
        );

        const scrollLeft = $container.scrollLeft();
        const scrollTop = $container.scrollTop();

        if (!result.records.length) {
            $container.empty().append(
                $('<p>').text(
                    'No sequences match the current selection.'
                )
            );

            return;
        }

        const consensus = this.getSequenceConsensus(result);

        const options = {
            differences: this.$root.find(
                '.sequence_differences'
            ).prop('checked'),
            colours: this.$root.find(
                '.sequence_colours'
            ).prop('checked')
        };

        const $table = $('<table>', {
            class: 'sequence_alignment_table',
            'aria-label': 'Aligned sequence fragments'
        });

        this.renderSequenceHeader(
            $table, result, consensus, options
        );

        const $body = $('<tbody>').appendTo($table);

        result.records.forEach(function(record) {
            this.renderSequenceRow(
                $body, record, result, consensus, options
            );
        }, this);

        $container.empty().append($table);

        $container.scrollLeft(scrollLeft);
        $container.scrollTop(scrollTop);
    };

    Landscape.prototype.renderSequenceHeader = function(
        $table, result, consensus, options
    ) {
        const self = this;

        const $head = $('<thead>').appendTo($table);
        const $positions = $('<tr>').appendTo($head);
        const $consensus = $('<tr>').appendTo($head);

        $('<th>', {
            class: 'sequence_identifier',
            scope: 'col'
        }).text(
            result.operation === 'translate'
                ? 'Protein group'
                : 'Allele ID'
        ).appendTo($positions);

        $('<th>', {
            class: 'sequence_identifier',
            scope: 'row'
        }).text('Consensus').appendTo($consensus);

        consensus.forEach(function(residue, index) {
            const position = result.start + index;

            const $cell = $('<th>', {
                class: 'sequence_coordinate',
                scope: 'col'
            }).appendTo($positions);

            const $button = $('<button>', {
                type: 'button',
                title: 'Select alignment position ' + position,
                'aria-label': 'Select alignment position ' + position,
                'aria-pressed': String(position === self.selected)
            }).text(
                index === 0 || position % 5 === 0
                    ? position
                    : '\u00b7'
            );

            $button.on('click', function() {
                self.selectSequencePosition(position);
            });

            $cell.append($button);

            self.createSequenceCell(
                residue,
                residue,
                position,
                {
                    differences: false,
                    colours: options.colours
                }
            ).appendTo($consensus);
        });
    };

    Landscape.prototype.renderSequenceRow = function(
        $body, record, result, consensus, options
    ) {
        const self = this;
        const $row = $('<tr>').appendTo($body);
        const $identifier = $('<th>', {
            class: 'sequence_identifier',
            scope: 'row'
        }).appendTo($row);

        if (result.dataset_type === 'isolate_sequences') {
            const label = result.operation === 'translate'
                ? record.id
                : record.allele_ids.join(', ');

            $('<button>', {
                type: 'button',
                class: 'sequence_record_id le_record_link',
                title: 'View isolate and allele membership for ' +
                    label
            }).text(label).on('click', function() {
                self.showIsolateGroupMembership(record.id, 0, label);
            }).appendTo($identifier);
        } else if (result.operation === 'translate') {
            $('<button>', {
                type: 'button',
                class: 'sequence_record_id le_record_link',
                title: 'View constituent alleles for ' + record.id
            }).text(record.id).on('click', function() {
                self.showProteinMembership(record.id);
            }).appendTo($identifier);
        } else {
            this.createAlleleLink(record.id)
                .addClass('sequence_record_id')
                .appendTo($identifier);
        }

        if (record.weight !== undefined) {
            let title = 'Allele designation occurrences';

            if (record.sequence_count !== undefined) {
                title += '; ' +
                    record.sequence_count.toLocaleString() +
                    ' distinct nucleotide sequences';
            }

            $('<span>', {
                class: 'sequence_record_weight',
                title: title
            }).text(
                ' (' + record.weight.toLocaleString() + ')'
            ).appendTo($identifier);
        }

        if (record.allele_count !== undefined) {
            $('<span>', {
                class: 'sequence_record_weight',
                title: 'Number of nucleotide allele definitions'
            }).text(
                ' (' + record.allele_count.toLocaleString() + ')'
            ).appendTo($identifier);
        }

        record.sequence.split('').forEach(function(residue, index) {
            self.createSequenceCell(
                residue,
                consensus[index],
                result.start + index,
                options
            ).appendTo($row);
        });
    };

    Landscape.prototype.createSequenceCell = function(
        residue, consensus, position, options
    ) {
        const self = this;
        residue = residue.toUpperCase();
        const difference = residue !== consensus;
        const $cell = $('<td>', {
            class: 'sequence_residue',
            title: 'Position ' + position + ': ' + residue
        });

        $cell.toggleClass(
            'sequence_difference', difference
        );

        $cell.toggleClass(
            'sequence_selected_position',
            position === this.selected
        );

        const displayed = options.differences && !difference
            ? '.'
            : residue;

        $('<span>').text(displayed).appendTo($cell);

        if (options.colours &&
            (!options.differences || difference)) {
            $cell[0].style.setProperty(
                '--sequence-residue-colour',
                colour(residue, this.data.data_type)
            );

            $cell.addClass('sequence_coloured');
        }

        $cell.on('click', function() {
            self.selectSequencePosition(position);
        });

        return $cell;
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

        const $previous = $('<button>', {
            type: 'button',
            class: 'button le_button',
            disabled: offset === 0
        });

        $('<span>', {
            class: 'fas fa-chevron-left',
            'aria-hidden': 'true'
        }).appendTo($previous);

        $previous.append(
            document.createTextNode('Previous')
        );

        $previous.on('click', function() {
            callback(Math.max(0, offset - limit));
        }).appendTo($controls);

        const first = offset < total ? offset + 1 : 0;
        const last = Math.min(offset + limit, total);

        $('<span>', {
            class: 'le_pagination_count'
        }).text(
            first.toLocaleString() + '\u2013' +
            last.toLocaleString() + ' of ' +
            total.toLocaleString()
        ).appendTo($controls);

        const $next = $('<button>', {
            type: 'button',
            class: 'button le_button',
            disabled: offset + limit >= total
        });

        $next.append(
            document.createTextNode('Next')
        );

        $('<span>', {
            class: 'fas fa-chevron-right',
            'aria-hidden': 'true'
        }).appendTo($next);

        $next.on('click', function() {
            callback(offset + limit);
        }).appendTo($controls);

        $container.append($controls);
        this.$root.find(
            '.variation_copy_all, .variation_analyse_alleles'
        ).prop('disabled', !result.allele_count);
    };

    Landscape.prototype.performSiteMembershipAction = function(action) {
        const self = this;
        const state = this.inspection;

        if (!state || this.inspectionRequest) {
            return;
        }

        const type = action === 'analyse'
            ? 'isolates'
            : this.$root.find('.variation_membership_type').val();

        const $status = this.$root.find('.variation_copy_status');

        this.performIsolateMembershipAction({
            action: action,
            endpoint: 'matchingMembers',
            parameters: {
                pos: state.position,
                residue: state.residue,
                membership_type: type
            },
            requestKey: 'matchingAllelesRequest',
            $status: $status,
            $buttons: this.$root.find(
                '.variation_copy_all_members, ' +
                '.variation_analyse_isolates'
            ),
            isCurrent: function() {
                return self.inspection === state &&
                    $status[0].isConnected;
            }
        });
    };

    Landscape.prototype.performIsolateMembershipAction = function(options) {
        const self = this;
        const action = options.action;
        const parameters = options.parameters;
        const key = options.requestKey;
        const $status = options.$status;
        const $buttons = options.$buttons;
        const isCurrent = options.isCurrent;

        if (!this.isIsolateDataset() ||
            !this.canInspect() ||
            !isCurrent() ||
            this[key]) {
            return;
        }

        if (action !== 'copy' && action !== 'analyse') {
            return;
        }

        const type = parameters.membership_type;

        if (type !== 'isolates' && type !== 'alleles') {
            return;
        }

        if (action === 'analyse' && type !== 'isolates') {
            return;
        }

        const unit = type === 'isolates' ? 'isolate' : 'allele';

        $buttons.prop('disabled', true);

        $status.text(
            'Retrieving all matching ' + unit + ' identifiers...'
        );

        const request = this.requestInspection(
            options.endpoint, parameters
        );

        this[key] = request;

        request.done(function(result) {
            if (self[key] !== request || !isCurrent()) {
                return;
            }

            const matchesSelection = result &&
                (parameters.group_id !== undefined
                    ? result.group_id === parameters.group_id
                    : result.position === parameters.pos &&
                    result.residue === parameters.residue);

            if (!result ||
                result.status !== 'ok' ||
                result.dataset_type !== 'isolate_sequences' ||
                result.locus !== self.data.resource.locus ||
                result.operation !== self.data.resource.operation ||
                result.membership_type !== type ||
                !matchesSelection ||
                !Array.isArray(result.ids) ||
                result.ids.length !== result.total) {
                $status.text(
                    (result && result.message) ||
                    'Complete membership is unavailable.'
                );
                return;
            }

            if (!result.ids.length) {
                $status.text(
                    'No matching ' + unit + ' identifiers.'
                );
                return;
            }

            if (action === 'analyse') {
                self.applyMatchingIsolates(result, $status);
            } else {
                self.copyMatchingIds(
                    result.ids, $status, unit, isCurrent
                );
            }
        });

        request.fail(function(xhr, status) {
            if (status !== 'abort' &&
                self[key] === request &&
                isCurrent()) {
                $status.text(
                    'Unable to retrieve matching ' +
                    unit + ' identifiers.'
                );
            }
        });

        request.always(function() {
            if (self[key] === request) {
                self[key] = null;

                if (isCurrent()) {
                    $buttons.prop('disabled', false);
                }
            }
        });
    };

    Landscape.prototype.performSiteAlleleAction = function(action) {
        const state = this.inspection;

        if (!state) {
            return;
        }

        this.performMatchingAlleleAction(
            action,
            {
                pos: state.position,
                residue: state.residue
            },
            this.$root.find('.variation_selection_status'),
            this.$root.find(
                '.variation_copy_all, .variation_analyse_alleles'
            )
        );
    };

    Landscape.prototype.performMatchingAlleleAction = function(
        action, parameters, $status, $buttons
    ) {
        const self = this;

        if (action !== 'copy' && action !== 'analyse') {
            return;
        }

        if (this.matchingAllelesRequest) {
            return;
        }

        $buttons.prop('disabled', true);
        $status.text('Retrieving matching allele identifiers...');

        const request = this.requestInspection(
            'matchingAlleles', parameters
        );

        this.matchingAllelesRequest = request;

        request.done(function(result) {
            if (self.matchingAllelesRequest !== request) {
                return;
            }

            if (result.status !== 'ok') {
                $status.text(
                    result.message ||
                    'Allele membership is unavailable.'
                );
                return;
            }

            if (!result.allele_ids.length) {
                $status.text('No matching allele definitions.');
                return;
            }

            if (action === 'copy') {
                self.copyMatchingAlleles(
                    result.allele_ids, $status
                );
            } else {
                self.applyMatchingAlleles(
                    result, $status
                );
            }
        });

        request.fail(function(xhr, status) {
            if (status !== 'abort' &&
                self.matchingAllelesRequest === request) {
                $status.text(
                    'Unable to retrieve matching allele identifiers.'
                );
            }
        });

        request.always(function() {
            if (self.matchingAllelesRequest === request) {
                self.matchingAllelesRequest = null;
                $buttons.prop('disabled', false);
            }
        });
    };

    Landscape.prototype.copyMatchingIds = function(
        ids, $status, unit, isCurrent = function() { return true; }
    ) {
        const self = this;
        const text = ids.join('\n');

        if (!isCurrent()) {
            return;
        }

        function fallback() {
            if (isCurrent()) {
                self.showCopyFallback(text, $status, unit);
            }
        }

        if (!navigator.clipboard ||
            !navigator.clipboard.writeText) {
            fallback();
            return;
        }

        navigator.clipboard.writeText(text).then(function() {
            if (isCurrent()) {
                $status.text(
                    ids.length.toLocaleString() +
                    ' ' + unit + ' identifiers copied.'
                );
            }
        }, fallback);
    };

    Landscape.prototype.copyMatchingAlleles = function(ids, $status) {
        this.copyMatchingIds(ids, $status, 'allele');
    };

    Landscape.prototype.showCopyFallback = function(
        text, $status, unit = 'allele'
    ) {
        $status.empty();

        $('<span>').text(
            'Select and copy the ' + unit + ' identifiers below.'
        ).appendTo($status);

        const $textarea = $('<textarea>', {
            class: 'le_copy_fallback',
            rows: 5,
            readonly: true,
            'aria-label': 'Matching ' + unit + ' identifiers'
        }).val(text).appendTo($status);

        $textarea[0].focus();
        $textarea[0].select();
    };

    Landscape.prototype.applyMatchingAlleles = function(result, $status) {
        const $form = $('#locus_explorer_form');

        if (!$form.length) {
            $status.text('The analysis selection form is unavailable.');
            return;
        }

        if ($form.find('#locus').val() !== result.locus) {
            $status.text(
                'The selected locus has changed. ' +
                'Reload the analysis before applying this selection.'
            );
            return;
        }

        const $analysis = $form.find(
            'button[name="analysis"][aria-current="page"]'
        );

        if (!$analysis.length) {
            $status.text('The current analysis could not be identified.');
            return;
        }

        $form.find('#selection').val('custom');

        $form.find('#allele_paste_list').val(
            result.allele_ids.join('\n')
        );

        $form.find('#selection').trigger('change');

        $form.find('#allele_paste_list').trigger('input');

        $analysis[0].click();
    };

    Landscape.prototype.applyMatchingIsolates = function(result, $status) {
        const $form = $('#locus_explorer_form');

        if (!$form.length ||
            $form.find('#le_database_type').val() !== 'isolates') {
            $status.text(
                'The isolate selection form is unavailable.'
            );
            return;
        }

        const locus = $form.find('#locus').val();

        if ($form.find('#selection_locus').val() !== result.locus ||
            (locus !== result.locus &&
                locus !== 'cn_' + result.locus)) {
            $status.text(
                'The selected locus has changed. ' +
                'Reload the analysis before applying this selection.'
            );
            return;
        }

        const $analysis = $form.find(
            'button[name="analysis"][aria-current="page"]'
        );

        const expectedAnalysis = result.operation === 'translate'
            ? 'translate'
            : 'snp';

        if ($analysis.val() !== expectedAnalysis) {
            $status.text(
                'The current analysis has changed. ' +
                'Reload the analysis before applying this selection.'
            );
            return;
        }

        const $ids = $form.find('#isolate_paste_list');

        if (!$ids.length) {
            $status.text(
                'The custom isolate selection field is unavailable.'
            );
            return;
        }

        $status.text(
            'Analysing ' + result.ids.length.toLocaleString() +
            ' matching isolates...'
        );

        $form.find('#selection').val('custom');
        $ids.val(result.ids.join('\n'));

        $form.find('#selection').trigger('change');
        $ids.trigger('input');

        $analysis[0].click();
    };

    Landscape.prototype.renderProteinAlleleActions = function(
        $container, groupId
    ) {
        const self = this;

        const $actions = $('<div>', {
            class: 'locus_variation_controls'
        }).appendTo($container);

        const $status = $('<div>', {
            class: 'protein_selection_status',
            role: 'status'
        });

        const $analyse = $('<button>', {
            type: 'button',
            class: 'small_submit le_button'
        }).text('Analyse protein group alleles');

        const $copy = $('<button>', {
            type: 'button',
            class: 'button le_button'
        }).text('Copy all group IDs');

        $actions.append($analyse, $copy);
        $container.append($status);

        const $buttons = $analyse.add($copy);

        $analyse.on('click', function() {
            self.performMatchingAlleleAction(
                'analyse',
                { group_id: groupId },
                $status,
                $buttons
            );
        });

        $copy.on('click', function() {
            self.performMatchingAlleleAction(
                'copy',
                { group_id: groupId },
                $status,
                $buttons
            );
        });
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
        this.$root.find('.variation_copy_status').empty();

        const $panel = this.$root.find(
            '.variation_protein_members'
        );

        const sameGroup =
            $panel.data('groupId') === groupId &&
            $panel.find('.protein_members_status').length > 0;

        $panel.prop('hidden', false);

        if (!sameGroup) {
            $panel.empty().data('groupId', groupId);

            $('<h4>').text(groupId + ' allele membership')
                .appendTo($panel);

            $('<p>', {
                class: 'protein_members_status',
                role: 'status'
            }).appendTo($panel);
            this.renderProteinAlleleActions($panel, groupId);

            $('<div>', {
                class: 'protein_members_ids'
            }).appendTo($panel);

            $('<div>', {
                class: 'protein_members_navigation'
            }).appendTo($panel);
        }

        const $status = $panel.find('.protein_members_status');
        const $members = $panel.find('.protein_members_ids');
        const $navigation = $panel.find('.protein_members_navigation');

        $status.text(
            sameGroup
                ? 'Updating allele identifiers...'
                : 'Retrieving allele identifiers...'
        );

        $members.addClass('le_updating')
            .attr('aria-busy', 'true')
            .prop('inert', true);

        $navigation.find('button').prop('disabled', true);

        function showError(message) {
            $status.text(message);
            $members.empty();
            $navigation.empty();
        }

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
                showError(
                    result.message ||
                    'Protein membership is unavailable.'
                );
                return;
            }

            $status.text(
                result.allele_count.toLocaleString() +
                ' constituent allele definition(s).'
            );

            self.renderAlleleIds(
                $members.empty(), result.allele_ids
            );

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
                showError('Unable to retrieve protein membership.');
            }
        });

        request.always(function() {
            if (self.proteinRequest === request) {
                self.proteinRequest = null;

                $members.removeClass('le_updating')
                    .attr('aria-busy', 'false')
                    .prop('inert', false);
            }
        });
    };

    Landscape.prototype.copyInspectionIds = function() {
        const self = this;
        const state = this.inspection;
        const $status = this.$root.find('.variation_copy_status');

        if (!this.displayedIds.length) {
            return;
        }

        const unit = this.isIsolateDataset() &&
            this.$root.find('.variation_membership_type').val() === 'isolates'
            ? 'isolate'
            : 'allele';

        this.copyMatchingIds(
            this.displayedIds,
            $status,
            unit,
            function() {
                return self.inspection === state &&
                    $status[0].isConnected;
            }
        );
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
        const self = this;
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

            $('<td>').text(profile.name).appendTo($row);

            const $matching = $('<td>').appendTo($row);

            if (profile.matching && self.data.dbtype === 'sequences') {
                $('<button>', {
                    type: 'button',
                    class: 'le_record_link',
                    title: 'View matching ' + profile.name + ' profiles'
                }).text(
                    profile.matching.toLocaleString()
                ).on('click', function() {
                    self.loadProfileMembers(profile.scheme_id, 0);
                }).appendTo($matching);
            } else {
                $matching.text(profile.matching.toLocaleString());
            }

            $('<td>').text(
                profile.total.toLocaleString()
            ).appendTo($row);

            $('<td>').text(
                percentage(profile.proportion)
            ).appendTo($row);

            $body.append($row);
        });

        $container.append($table);
        $('<section>', {
            class: 'variation_profile_members',
            hidden: true
        }).appendTo($container);

        $('<p>', {
            class: 'comment'
        }).text(
            'Percentages are calculated from all accessible defined ' +
            'profiles in each scheme, not isolate frequencies.'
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
                class: 'locus_explorer_metric'
            });

            $('<div>', {
                class: 'locus_explorer_metric_label'
            }).text(item[0]).appendTo($item);

            $('<div>', {
                class: 'locus_explorer_metric_value'
            }).text(
                item[1] === null || item[1] === undefined
                    ? '-'
                    : typeof item[1] === 'number'
                        ? item[1].toLocaleString()
                        : item[1]
            ).appendTo($item);

            $summary.append($item);
        });
    };

    Landscape.prototype.updateSiteLink = function(site) {
        const resource = this.data.resource;
        const $link = this.$root.find('.variation_site_link');

        if (!this.canInspect() ||
            this.isIsolateDataset() ||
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


    Landscape.prototype.initialiseSequenceExplorer = function() {
        const self = this;
        const $viewer = this.$root.find(
            '.variation_sequence_explorer'
        );

        if (!$viewer.length || !this.canInspect()) {
            return;
        }

        $viewer.prop('hidden', false);
        const translated =
            this.data.resource.operation === 'translate';

        $viewer.find('.sequence_filter option[value="proteins"]')
            .prop('hidden', !translated)
            .prop('disabled', !translated);

        $viewer.on('toggle', function() {
            if (this.open) {
                self.updateSequenceFilterControl();
                self.updateSequenceExplorer();
            } else {
                self.cancelSequenceRequest();
                self.closeSequenceProteinMembership();
            }
        });

        $viewer.find('.sequence_width').on('change', function() {
            self.updateSequenceExplorer();
        });

        $viewer.find('.sequence_rows').on('change', function() {
            self.sequenceOffset = 0;
            self.updateSequenceExplorer();
        });
        $viewer.find('.sequence_sort').on('change', function() {
            self.sequenceOffset = 0;
            self.updateSequenceExplorer();
        });

        $viewer.find('.sequence_position').on('change', function() {
            self.selectPosition(Number(this.value));
        });

        $viewer.find('.sequence_previous').on('click', function() {
            self.navigateSequenceRegion(-1);
        });

        $viewer.find('.sequence_next').on('click', function() {
            self.navigateSequenceRegion(1);
        });

        $viewer.find(
            '.sequence_differences, .sequence_colours'
        ).on('change', function() {
            if (self.sequenceResult) {
                self.renderSequenceAlignment(self.sequenceResult);
            }
        });


        $viewer.find('.sequence_filter').on('change', function() {
            self.setSequenceSelectionMode(this.value);
        });

        $viewer.find('.sequence_load_ids').on('click', function() {
            self.loadSelectedSequenceIds();
        });
        $viewer.find('.sequence_protein_close').on('click', function() {
            self.closeSequenceProteinMembership();
        });
        $viewer.find('.sequence_membership_type')
            .on('change', function() {
                const $panel = $viewer.find(
                    '.sequence_protein_members'
                );

                const groupId = $panel.data('groupId');

                if (groupId && !$panel.prop('hidden')) {
                    self.showIsolateGroupMembership(groupId, 0);
                }
            });
    };

    Landscape.prototype.setSequenceSelectionMode = function(mode) {
        this.sequenceSelectionMode = mode;
        this.sequenceOffset = 0;

        if (mode === 'site' && this.inspection) {
            this.sequenceFilter = {
                position: this.inspection.position,
                residue: this.inspection.residue
            };
        } else {
            this.sequenceFilter = null;
        }

        this.sequenceCustomIds = [];

        this.$root.find('.sequence_selection_ids').val('');
        this.$root.find('.sequence_selection_status').empty();

        this.updateSequenceFilterControl();

        if (this.isCustomSequenceMode(mode)) {
            this.cancelSequenceRequest();

            this.showSequenceError(
                'Enter identifiers and select Load sequences.'
            );

            return;
        }

        this.updateSequenceExplorer();
    };

    Landscape.prototype.cancelGroupMembershipAction = function() {
        const request = this.groupMembershipActionRequest;

        this.groupMembershipActionRequest = null;

        if (request) {
            request.abort();
        }
    };

    Landscape.prototype.closeSequenceProteinMembership = function() {
        const request = this.sequenceProteinRequest;

        this.sequenceProteinRequest = null;

        if (request) {
            request.abort();
        }

        this.$root.find('.sequence_protein_members')
            .prop('hidden', true);

        this.$root.find(
            '.sequence_protein_ids, ' +
            '.sequence_protein_navigation, ' +
            '.sequence_protein_status,' +
            '.sequence_protein_actions'
        ).empty();
        this.cancelGroupMembershipAction();

        if (!this.isIsolateDataset()) {
            this.cancelMatchingAlleleRequest();
        }
    };

    Landscape.prototype.cancelMatchingAlleleRequest = function() {
        const request = this.matchingAllelesRequest;

        this.matchingAllelesRequest = null;

        if (request) {
            request.abort();
        }
    };

    Landscape.prototype.renderIsolateGroupActions = function(
        $panel, result
    ) {
        const self = this;

        const $container = $panel.find(
            '.sequence_protein_actions'
        ).empty();

        const $actions = $('<div>', {
            class: 'locus_variation_controls le_membership_actions'
        }).appendTo($container);

        const $status = $('<div>', {
            class: 'protein_selection_status',
            role: 'status'
        }).appendTo($container);

        const unit = result.membership_type === 'isolates'
            ? 'isolate'
            : 'allele';

        const $copy = $('<button>', {
            type: 'button',
            class: 'button le_button'
        }).text(
            'Copy displayed ' + unit + ' IDs'
        ).prop(
            'disabled', !result.ids.length
        );

        const $copyAll = $('<button>', {
            type: 'button',
            class: 'button le_button'
        }).text(
            'Copy all matching ' + unit + ' IDs'
        ).prop(
            'disabled', !result.total
        );

        const $analyse = $('<button>', {
            type: 'button',
            class: 'small_submit le_button',
            title: 'Analyse all eligible allele designations ' +
                'in the matching isolates'
        }).text(
            'Analyse matching isolates'
        ).prop(
            'disabled', !result.isolate_count
        );

        $actions.append($copy, $copyAll, $analyse);

        function isCurrent() {
            return !$panel.prop('hidden') &&
                $status[0].isConnected &&
                $.contains($panel[0], $status[0]);
        }

        $copy.on('click', function() {
            if (isCurrent()) {
                self.copyMatchingIds(
                    result.ids, $status, unit, isCurrent
                );
            }
        });

        function performAction(action) {
            self.performIsolateMembershipAction({
                action: action,
                endpoint: 'matchingGroupMembers',
                parameters: {
                    group_id: result.group_id,
                    membership_type: action === 'analyse'
                        ? 'isolates'
                        : result.membership_type
                },
                requestKey: 'groupMembershipActionRequest',
                $status: $status,
                $buttons: $copy.add($copyAll).add($analyse),
                isCurrent: isCurrent
            });
        }

        $copyAll.on('click', function() {
            performAction('copy');
        });

        $analyse.on('click', function() {
            performAction('analyse');
        });
    };

    Landscape.prototype.showIsolateGroupMembership = function(
        groupId, offset = 0, label = null
    ) {
        const self = this;

        if (!this.isIsolateDataset() || !this.canInspect()) {
            return;
        }
        this.cancelGroupMembershipAction();

        if (this.sequenceProteinRequest) {
            const previous = this.sequenceProteinRequest;
            this.sequenceProteinRequest = null;
            previous.abort();
        }

        const $panel = this.$root.find(
            '.sequence_protein_members'
        );
        const displayLabel = label ||
            ($panel.data('groupId') === groupId
                ? $panel.data('groupLabel')
                : null) ||
            groupId;

        $panel.data('groupLabel', displayLabel);

        const $status = $panel.find('.sequence_protein_status');
        const $members = $panel.find('.sequence_protein_ids');
        const $navigation = $panel.find(
            '.sequence_protein_navigation'
        );

        const type = $panel.find(
            '.sequence_membership_type'
        ).val() || 'isolates';

        const isolates = type === 'isolates';
        const unit = isolates ? 'isolate' : 'allele';

        const sameGroup = !$panel.prop('hidden') &&
            $panel.data('groupId') === groupId &&
            $panel.data('membershipType') === type;

        $panel.data('groupId', groupId)
            .data('membershipType', type)
            .prop('hidden', false);

        $panel.find('.sequence_protein_heading')
            .text(displayLabel + ' — membership');

        $panel.find('.sequence_protein_actions').empty();

        if (!sameGroup) {
            $members.empty();
            $navigation.empty();
        }

        $status.text(
            'Retrieving matching ' + unit + ' identifiers...'
        );

        $members.addClass('le_updating')
            .attr('aria-busy', 'true')
            .prop('inert', true);

        $navigation.find('button').prop('disabled', true);

        function showError(message) {
            $status.text(message);
            $members.empty();
            $navigation.empty();
        }

        const request = this.requestInspection('groupMembers', {
            group_id: groupId,
            membership_type: type,
            offset: offset,
            limit: 50
        });

        this.sequenceProteinRequest = request;

        request.done(function(result) {
            if (self.sequenceProteinRequest !== request) {
                return;
            }

            if (result.status !== 'ok' ||
                result.group_id !== groupId ||
                result.membership_type !== type ||
                !Array.isArray(result.ids)) {
                showError(
                    result.message ||
                    'Sequence group membership is unavailable.'
                );
                return;
            }

            let description =
                result.isolate_count.toLocaleString() +
                ' matching isolates; ' +
                result.allele_count.toLocaleString() +
                ' distinct alleles; ' +
                result.occurrence_count.toLocaleString() +
                ' allele occurrences.';

            if (result.operation === 'translate') {
                description += ' ' +
                    result.sequence_count.toLocaleString() +
                    ' distinct nucleotide sequences.';
            }

            $status.text(description);

            self.renderNomenclatureIds(
                $members.empty(),
                result.ids,
                function(id) {
                    return isolates
                        ? self.createIsolateLink(id)
                        : self.createAlleleLink(id);
                }
            );

            self.renderInspectionPagination(
                $navigation,
                result,
                function(nextOffset) {
                    self.showIsolateGroupMembership(
                        groupId, nextOffset
                    );
                }
            );
            self.renderIsolateGroupActions($panel, result);
        });

        request.fail(function(xhr, status) {
            if (status !== 'abort' &&
                self.sequenceProteinRequest === request) {
                showError('Unable to retrieve group membership.');
            }
        });

        request.always(function() {
            if (self.sequenceProteinRequest === request) {
                self.sequenceProteinRequest = null;

                $members.removeClass('le_updating')
                    .attr('aria-busy', 'false')
                    .prop('inert', false);
            }
        });
    };

    Landscape.prototype.showProteinMembership = function(groupId, offset = 0) {
        const self = this;

        if (this.data.resource.operation !== 'translate') {
            return;
        }

        if (this.sequenceProteinRequest) {
            const previous = this.sequenceProteinRequest;
            this.sequenceProteinRequest = null;
            previous.abort();
        }

        const $panel = this.$root.find(
            '.sequence_protein_members'
        );

        const sameGroup = !$panel.prop('hidden') &&
            $panel.data('groupId') === groupId;

        const $status = $panel.find('.sequence_protein_status');
        const $members = $panel.find('.sequence_protein_ids');
        const $navigation = $panel.find(
            '.sequence_protein_navigation'
        );

        $panel.data('groupId', groupId)
            .prop('hidden', false);

        $panel.find('.sequence_protein_heading')
            .text(groupId + ' — allele membership');

        if (!sameGroup) {
            $members.empty();
            $navigation.empty();
            this.renderProteinAlleleActions(
                $panel.find('.sequence_protein_actions').empty(),
                groupId
            );
            this.cancelMatchingAlleleRequest();
        }

        $status.text('Retrieving allele identifiers...');

        $members.addClass('le_updating')
            .attr('aria-busy', 'true')
            .prop('inert', true);

        $navigation.find('button').prop('disabled', true);

        function showError(message) {
            $status.text(message);
            $members.empty();
            $navigation.empty();
        }

        const request = this.requestInspection('proteinMembers', {
            group_id: groupId,
            offset: offset,
            limit: 50
        });

        this.sequenceProteinRequest = request;

        request.done(function(result) {
            if (self.sequenceProteinRequest !== request) {
                return;
            }

            if (result.status !== 'ok') {
                showError(
                    result.message ||
                    'Protein membership is unavailable.'
                );
                return;
            }

            $status.text(
                result.allele_count.toLocaleString() +
                ' constituent allele definition(s).'
            );

            self.renderNomenclatureIds(
                $members.empty(),
                result.allele_ids,
                function(id) {
                    return self.createAlleleLink(id);
                }
            );

            self.renderInspectionPagination(
                $navigation,
                result,
                function(nextOffset) {
                    self.showProteinMembership(
                        groupId, nextOffset
                    );
                }
            );
        });

        request.fail(function(xhr, status) {
            if (status !== 'abort' &&
                self.sequenceProteinRequest === request) {
                showError('Unable to retrieve protein membership.');
            }
        });

        request.always(function() {
            if (self.sequenceProteinRequest === request) {
                self.sequenceProteinRequest = null;

                $members.removeClass('le_updating')
                    .attr('aria-busy', 'false')
                    .prop('inert', false);
            }
        });
    };

    Landscape.prototype.renderNomenclatureIds = function(
        $container, ids, createLink
    ) {
        const $grid = $('<div>', {
            class: 'variation_allele_grid'
        });

        ids.forEach(function(id) {
            createLink(id)
                .addClass('variation_allele_id')
                .appendTo($grid);
        });

        $container.append($grid);
    };

    Landscape.prototype.loadSelectedSequenceIds = function() {
        const mode = this.sequenceSelectionMode;

        if (!this.isCustomSequenceMode(mode)) {
            return;
        }

        const text = this.$root.find(
            '.sequence_selection_ids'
        ).val();

        const ids = Array.from(new Set(
            text.trim().split(/\s+/).filter(Boolean)
        ));

        const $status = this.$root.find(
            '.sequence_selection_status'
        );

        if (!ids.length) {
            $status.text('Enter at least one identifier.');
            return;
        }

        if (ids.length > 1000) {
            $status.text('Select no more than 1,000 identifiers.');
            return;
        }

        if (new TextEncoder().encode(ids.join('\n')).length > 65536) {
            $status.text('The identifier list is too long.');
            return;
        }

        this.sequenceCustomIds = ids;
        this.sequenceOffset = 0;

        $status.text(
            ids.length.toLocaleString() +
            ' distinct identifier(s) requested.'
        );

        this.updateSequenceFilterControl();
        this.updateSequenceExplorer();
    };

    Landscape.prototype.getNomenclatureLink = function(page, parameters) {
        if (this.data.dbtype !== 'sequences') {
            return null;
        }

        const resource = this.data.resource;

        if (!resource) {
            return null;
        }

        return this.data.script + '?' + $.param(
            Object.assign({
                db: resource.db,
                page: page
            }, parameters)
        );
    };

    Landscape.prototype.createIsolateLink = function(id) {
        const url = this.data.script + '?' + $.param({
            db: this.data.resource.db,
            page: 'info',
            id: id
        });

        return $('<a>', {
            href: url,
            target: '_blank',
            rel: 'noopener noreferrer',
            title: 'View isolate ' + id + ' information'
        }).text(id);
    };

    Landscape.prototype.createAlleleLink = function(id) {
        const url = this.getNomenclatureLink('alleleInfo', {
            locus: this.data.resource.locus,
            allele_id: id
        });

        if (!url) {
            return $('<span>').text(id);
        }

        return $('<a>', {
            href: url,
            target: '_blank',
            rel: 'noopener noreferrer',
            title: 'View allele ' + id + ' information'
        }).text(id);
    };

    Landscape.prototype.createProfileLink = function(schemeId, id) {
        const url = this.getNomenclatureLink('profileInfo', {
            scheme_id: schemeId,
            profile_id: id
        });

        if (!url) {
            return $('<span>').text(id);
        }

        return $('<a>', {
            href: url,
            target: '_blank',
            rel: 'noopener noreferrer',
            title: 'View profile ' + id + ' information'
        }).text(id);
    };

    function percentage(value) {
        return value === null || value === undefined
            ? '\u2014'
            : format(value * 100, 2) + '%';
    }

    function renderCodonPropertyLegend($legend) {
        $legend.empty();

        proteinPropertyLegend.forEach(function(item) {
            const $key = $('<span>', {
                class: 'variation_legend_item'
            });

            $('<span>', {
                class: 'variation_colour_key'
            }).css(
                'background-color',
                colour(item[0], 'peptide')
            ).appendTo($key);

            $key.append(document.createTextNode(item[1]));
            $legend.append($key);
        });
    }

    function generatePropertyChart(config, residues) {
        const $panel = $(config.bindto)
            .closest('.locus_explorer_chart_panel');

        const $selector = $panel.find('.le_codon_colouring');
        const $legend = $panel.find('.le_codon_colour_legend');

        let chart;

        config.data.color = function(defaultColour, datum) {
            if ($selector.val() !== 'properties') {
                return defaultColour;
            }

            if (!datum || !Number.isInteger(datum.index)) {
                return defaultColour;
            }

            const residue = residues[datum.index];

            return residue === undefined
                ? defaultColour
                : colour(residue, 'peptide');
        };

        function updateLegend() {
            const enabled = $selector.val() === 'properties';

            if (enabled) {
                renderCodonPropertyLegend($legend);
            }

            $legend.prop('hidden', !enabled);
        }

        chart = bb.generate(config);

        $selector.on('change.lePropertyChart', function() {
            updateLegend();
            chart.flush();
        });

        updateLegend();

        return chart;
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
        $(document)
            .off('click.locusProteinGroup', '#protein_groups .le_load_protein')
            .on('click.locusProteinGroup', '#protein_groups .le_load_protein',
                function() {
                    const landscape = $('.locus_variation_landscape')
                        .filter(function() {
                            const instance = $.data(
                                this, 'variationLandscape'
                            );

                            return instance &&
                                instance.data.resource &&
                                instance.data.resource.operation === 'translate';
                        })
                        .first()
                        .data('variationLandscape');

                    if (landscape) {
                        landscape.loadProteinSequence(
                            $(this).attr('data-group-id')
                        );
                    }
                }
            );
    }

    return {
        initialise: initialise,
        generatePropertyChart: generatePropertyChart
    };
}());
