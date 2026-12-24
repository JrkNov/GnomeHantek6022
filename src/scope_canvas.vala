using Gtk;
using Cairo;

namespace GnomeHantek {
    public class ScopeCanvas : Gtk.DrawingArea {
        private unowned double[]? ch1_buf = null;
        private unowned double[]? ch2_buf = null;
        private int sample_count = 0;

        public bool ch1_enabled { get; set; default = true; }
        public bool ch2_enabled { get; set; default = true; }

        public double ch1_volts_per_div { get; set; default = 1.0; }
        public double ch2_volts_per_div { get; set; default = 1.0; }
        public double ch1_probe_mult { get; set; default = 1.0; }
        public double ch2_probe_mult { get; set; default = 1.0; }
        public double ch1_offset_divs { get; set; default = 0.0; }
        public double ch2_offset_divs { get; set; default = 0.0; }

        public double time_per_div_sec { get; set; default = 0.0005; }
        public double sample_rate_hz { get; set; default = 1000000.0; }

        public double trigger_level_volts { get; set; default = 0.0; }
        public int trigger_source { get; set; default = 0; } /* 0 = CH1, 1 = CH2 */
        public bool trigger_rising { get; set; default = true; }
        public bool show_trigger_line { get; set; default = true; }

        private const int DIVS_X = 10;
        private const int DIVS_Y = 8;

        /* Smoothed measurement state for readable, non-jittering numeric readout */
        private int64 last_stats_update_us = 0;
        private string cached_ch1_stats = "";
        private string cached_ch2_stats = "";
        private double ema_vpp1 = 0.0;
        private double ema_max1 = 0.0;
        private double ema_min1 = 0.0;
        private double ema_freq1 = 0.0;
        private bool ema_init1 = false;

        private double ema_vpp2 = 0.0;
        private double ema_max2 = 0.0;
        private double ema_min2 = 0.0;
        private double ema_freq2 = 0.0;
        private bool ema_init2 = false;

        public ScopeCanvas () {
            hexpand = true;
            vexpand = true;
            set_draw_func (draw_scope);
        }

        public void reset_stats () {
            ema_init1 = false;
            ema_init2 = false;
            last_stats_update_us = 0;
            cached_ch1_stats = "";
            cached_ch2_stats = "";
        }

        /* Zero-copy buffer binding to avoid heap allocations on every frame */
        public void update_buffers (double[] ch1, double[] ch2, int count) {
            this.ch1_buf = ch1;
            this.ch2_buf = ch2;
            this.sample_count = count;
        }

        private void draw_scope (Gtk.DrawingArea area, Context cr, int width, int height) {
            render_to_context (cr, width, height, false);
        }

        public bool export_png (string filename, int width = 1280, int height = 720) {
            var surface = new ImageSurface (Format.ARGB32, width, height);
            var cr = new Context (surface);
            render_to_context (cr, width, height, true);
            var status = surface.write_to_png (filename);
            surface.finish ();
            return status == Status.SUCCESS;
        }

        public void render_to_context (Context cr, int width, int height, bool is_export) {
            double margin_left = 68.0;
            double margin_right = 68.0;
            double margin_top = is_export ? 44.0 : 24.0;
            double margin_bottom = 62.0;

            double plot_w = width - margin_left - margin_right;
            double plot_h = height - margin_top - margin_bottom;
            if (plot_w <= 10 || plot_h <= 10) return;

            /* Color palette: dark screen theme vs. high-contrast white print theme */
            double ch1_r = is_export ? 0.76 : 0.98;
            double ch1_g = is_export ? 0.40 : 0.80;
            double ch1_b = is_export ? 0.00 : 0.18;

            double ch2_r = is_export ? 0.00 : 0.18;
            double ch2_g = is_export ? 0.37 : 0.82;
            double ch2_b = is_export ? 0.72 : 0.98;

            double trig_r = is_export ? 0.78 : 0.96;
            double trig_g = is_export ? 0.12 : 0.36;
            double trig_b = is_export ? 0.12 : 0.36;

            /* Outer background */
            if (is_export) {
                cr.set_source_rgb (1.00, 1.00, 1.00);
            } else {
                cr.set_source_rgb (0.08, 0.09, 0.11);
            }
            cr.rectangle (0, 0, width, height);
            cr.fill ();

            /* Plot area background */
            if (is_export) {
                cr.set_source_rgb (0.98, 0.99, 1.00);
            } else {
                cr.set_source_rgb (0.05, 0.06, 0.08);
            }
            cr.rectangle (margin_left, margin_top, plot_w, plot_h);
            cr.fill ();

            /* Header summary for PNG export */
            if (is_export) {
                cr.select_font_face ("Sans", FontSlant.NORMAL, FontWeight.BOLD);
                cr.set_font_size (13.0);
                cr.set_source_rgb (0.10, 0.12, 0.16);
                string header_text = "GnomeHantek6022  |  CH1: %s/div  |  CH2: %s/div  |  Timebase: %s/div  |  Rate: %.2f MS/s".printf (
                    format_voltage (ch1_volts_per_div * ch1_probe_mult),
                    format_voltage (ch2_volts_per_div * ch2_probe_mult),
                    format_time (time_per_div_sec),
                    sample_rate_hz / 1e6
                ).replace (",", ".");
                cr.move_to (margin_left, 26.0);
                cr.show_text (header_text);
            }

            /* Grid lines */
            cr.set_line_width (1.0);
            for (int ix = 0; ix <= DIVS_X; ix++) {
                double x = margin_left + (plot_w / DIVS_X) * ix;
                cr.set_source_rgba (is_export ? 0.55 : 0.35, is_export ? 0.60 : 0.40, is_export ? 0.68 : 0.48, (ix == DIVS_X / 2) ? 0.65 : 0.30);
                cr.move_to (x, margin_top);
                cr.line_to (x, margin_top + plot_h);
                cr.stroke ();
            }

            for (int iy = 0; iy <= DIVS_Y; iy++) {
                double y = margin_top + (plot_h / DIVS_Y) * iy;
                cr.set_source_rgba (is_export ? 0.55 : 0.35, is_export ? 0.60 : 0.40, is_export ? 0.68 : 0.48, (iy == DIVS_Y / 2) ? 0.65 : 0.30);
                cr.move_to (margin_left, y);
                cr.line_to (margin_left + plot_w, y);
                cr.stroke ();
            }

            /* Plot border */
            cr.set_source_rgba (is_export ? 0.25 : 0.50, is_export ? 0.30 : 0.56, is_export ? 0.38 : 0.65, is_export ? 0.85 : 0.50);
            cr.rectangle (margin_left, margin_top, plot_w, plot_h);
            cr.stroke ();

            /* Axis labels */
            cr.select_font_face ("Sans", FontSlant.NORMAL, FontWeight.NORMAL);
            cr.set_font_size (11.0);

            /* Y Axis Left (CH1 scale) */
            if (ch1_enabled) {
                cr.set_source_rgb (ch1_r, ch1_g, ch1_b);
                for (int iy = 0; iy <= DIVS_Y; iy++) {
                    double y = margin_top + (plot_h / DIVS_Y) * iy;
                    double div_offset = (DIVS_Y / 2.0) - iy - ch1_offset_divs;
                    double volts = div_offset * ch1_volts_per_div * ch1_probe_mult;
                    string label = format_voltage (volts);
                    cr.move_to (6.0, y + 4.0);
                    cr.show_text (label);
                }
            }

            /* Y Axis Right (CH2 scale) */
            if (ch2_enabled) {
                cr.set_source_rgb (ch2_r, ch2_g, ch2_b);
                for (int iy = 0; iy <= DIVS_Y; iy++) {
                    double y = margin_top + (plot_h / DIVS_Y) * iy;
                    double div_offset = (DIVS_Y / 2.0) - iy - ch2_offset_divs;
                    double volts = div_offset * ch2_volts_per_div * ch2_probe_mult;
                    string label = format_voltage (volts);
                    cr.move_to (margin_left + plot_w + 8.0, y + 4.0);
                    cr.show_text (label);
                }
            }

            /* X Axis (Time scale) */
            cr.set_source_rgb (is_export ? 0.15 : 0.78, is_export ? 0.18 : 0.82, is_export ? 0.22 : 0.88);
            for (int ix = 0; ix <= DIVS_X; ix += 2) {
                double x = margin_left + (plot_w / DIVS_X) * ix;
                double t_sec = ix * time_per_div_sec;
                string label = format_time (t_sec);
                TextExtents ext;
                cr.text_extents (label, out ext);
                cr.move_to (x - (ext.width / 2.0), margin_top + plot_h + 18.0);
                cr.show_text (label);
            }

            /* GND zero-level markers: CH1 on left edge, CH2 on right edge */
            double div_h = plot_h / DIVS_Y;
            if (ch1_enabled) {
                double y1 = margin_top + (plot_h / 2.0) - (ch1_offset_divs * div_h);
                if (y1 >= margin_top && y1 <= margin_top + plot_h) {
                    cr.set_source_rgb (ch1_r, ch1_g, ch1_b);
                    cr.move_to (margin_left - 8.0, y1 - 4.5);
                    cr.line_to (margin_left, y1);
                    cr.line_to (margin_left - 8.0, y1 + 4.5);
                    cr.close_path ();
                    cr.fill ();

                    cr.set_source_rgba (ch1_r, ch1_g, ch1_b, is_export ? 0.45 : 0.32);
                    cr.set_line_width (1.0);
                    cr.set_dash ({ 2.0, 4.0 }, 0);
                    cr.move_to (margin_left, y1);
                    cr.line_to (margin_left + plot_w, y1);
                    cr.stroke ();
                    cr.set_dash ({}, 0);
                }
            }
            if (ch2_enabled) {
                double y2 = margin_top + (plot_h / 2.0) - (ch2_offset_divs * div_h);
                if (y2 >= margin_top && y2 <= margin_top + plot_h) {
                    double right_x = margin_left + plot_w;
                    cr.set_source_rgb (ch2_r, ch2_g, ch2_b);
                    cr.move_to (right_x + 8.0, y2 - 4.5);
                    cr.line_to (right_x, y2);
                    cr.line_to (right_x + 8.0, y2 + 4.5);
                    cr.close_path ();
                    cr.fill ();

                    cr.set_source_rgba (ch2_r, ch2_g, ch2_b, is_export ? 0.45 : 0.32);
                    cr.set_line_width (1.0);
                    cr.set_dash ({ 2.0, 4.0 }, 0);
                    cr.move_to (margin_left, y2);
                    cr.line_to (right_x, y2);
                    cr.stroke ();
                    cr.set_dash ({}, 0);
                }
            }

            /* Trigger edge tick mark outside plot border */
            if (show_trigger_line) {
                double trig_v_div = (trigger_source == 0) ? (ch1_volts_per_div * ch1_probe_mult) : (ch2_volts_per_div * ch2_probe_mult);
                double trig_off = (trigger_source == 0) ? ch1_offset_divs : ch2_offset_divs;
                double center_y = margin_top + plot_h / 2.0 - (trig_off * div_h);
                double px_per_volt = div_h / trig_v_div;
                double trig_y = center_y - (trigger_level_volts * px_per_volt);
                if (trig_y >= margin_top && trig_y <= margin_top + plot_h) {
                    cr.set_source_rgb (trig_r, trig_g, trig_b);
                    cr.set_font_size (10.0);
                    if (trigger_source == 0) {
                        cr.move_to (margin_left - 17.0, trig_y + 3.5);
                        cr.show_text ("T");
                    } else {
                        cr.move_to (margin_left + plot_w + 10.0, trig_y + 3.5);
                        cr.show_text ("T");
                    }
                }
            }

            /* Find trigger index so waveform stays locked */
            bool triggered = false;
            int start_idx = find_trigger_index (out triggered);

            /* Clip to plot area for waveforms */
            cr.save ();
            cr.rectangle (margin_left, margin_top, plot_w, plot_h);
            cr.clip ();

            /* Trigger level indicator line */
            if (show_trigger_line) {
                double trig_v_div = (trigger_source == 0) ? (ch1_volts_per_div * ch1_probe_mult) : (ch2_volts_per_div * ch2_probe_mult);
                double trig_off = (trigger_source == 0) ? ch1_offset_divs : ch2_offset_divs;
                double center_y = margin_top + plot_h / 2.0 - (trig_off * (plot_h / DIVS_Y));
                double px_per_volt = (plot_h / DIVS_Y) / trig_v_div;
                double trig_y = center_y - (trigger_level_volts * px_per_volt);

                if (trig_y >= margin_top && trig_y <= margin_top + plot_h) {
                    cr.set_source_rgba (trig_r, trig_g, trig_b, is_export ? 0.65 : 0.45);
                    cr.set_line_width (1.0);
                    cr.set_dash ({ 8.0, 6.0 }, 0);
                    cr.move_to (margin_left, trig_y);
                    cr.line_to (margin_left + plot_w, trig_y);
                    cr.stroke ();
                    cr.set_dash ({}, 0);
                }
            }

            if (ch1_enabled && ch1_buf != null && sample_count > start_idx + 1) {
                draw_channel (cr, ch1_buf, sample_count, start_idx, ch1_volts_per_div, ch1_probe_mult, ch1_offset_divs,
                              margin_left, margin_top, plot_w, plot_h, ch1_r, ch1_g, ch1_b);
            }

            if (ch2_enabled && ch2_buf != null && sample_count > start_idx + 1) {
                draw_channel (cr, ch2_buf, sample_count, start_idx, ch2_volts_per_div, ch2_probe_mult, ch2_offset_divs,
                              margin_left, margin_top, plot_w, plot_h, ch2_r, ch2_g, ch2_b);
            }

            cr.restore ();

            /* Bottom measurement readout bar */
            draw_measurements (cr, margin_left, margin_top + plot_h + 40.0, plot_w, start_idx, triggered, is_export);
        }

        private void draw_measurements (Context cr, double x, double y, double width, int start_idx, bool triggered, bool force_refresh) {
            double ch1_r = force_refresh ? 0.76 : 0.98;
            double ch1_g = force_refresh ? 0.40 : 0.80;
            double ch1_b = force_refresh ? 0.00 : 0.18;
            double ch2_r = force_refresh ? 0.00 : 0.18;
            double ch2_g = force_refresh ? 0.37 : 0.82;
            double ch2_b = force_refresh ? 0.72 : 0.98;
            cr.select_font_face ("Sans", FontSlant.NORMAL, FontWeight.BOLD);
            cr.set_font_size (11.0);

            /* Trigger state badge */
            if (triggered) {
                cr.set_source_rgb (force_refresh ? 0.10 : 0.30, force_refresh ? 0.55 : 0.85, force_refresh ? 0.22 : 0.45);
                cr.move_to (x, y);
                cr.show_text ("TRIG'D");
            } else {
                cr.set_source_rgb (force_refresh ? 0.68 : 0.85, force_refresh ? 0.42 : 0.65, force_refresh ? 0.05 : 0.25);
                cr.move_to (x, y);
                cr.show_text ("AUTO");
            }

            int64 now_us = get_monotonic_time ();
            bool refresh_text = force_refresh || (now_us - last_stats_update_us >= 250000);
            if (refresh_text) {
                last_stats_update_us = now_us;
            }

            double cursor_x = x + 68.0;

            if (ch1_enabled && ch1_buf != null && sample_count > start_idx + 2) {
                if (refresh_text || cached_ch1_stats == "") {
                    cached_ch1_stats = compute_channel_stats (
                        "CH1", ch1_buf, sample_count, start_idx, ch1_volts_per_div, ch1_probe_mult,
                        ref ema_vpp1, ref ema_max1, ref ema_min1, ref ema_freq1, ref ema_init1
                    );
                }
                cr.set_source_rgb (ch1_r, ch1_g, ch1_b);
                cr.move_to (cursor_x, y);
                cr.show_text (cached_ch1_stats);
                cursor_x += (width - 68.0) * 0.5;
            }

            if (ch2_enabled && ch2_buf != null && sample_count > start_idx + 2) {
                if (refresh_text || cached_ch2_stats == "") {
                    cached_ch2_stats = compute_channel_stats (
                        "CH2", ch2_buf, sample_count, start_idx, ch2_volts_per_div, ch2_probe_mult,
                        ref ema_vpp2, ref ema_max2, ref ema_min2, ref ema_freq2, ref ema_init2
                    );
                }
                cr.set_source_rgb (ch2_r, ch2_g, ch2_b);
                cr.move_to (cursor_x, y);
                cr.show_text (cached_ch2_stats);
            }
        }

        private string compute_channel_stats (string name, double[] samples, int total_len, int start_idx,
                                              double volts_per_div, double probe_mult,
                                              ref double ema_vpp, ref double ema_max,
                                              ref double ema_min, ref double ema_freq, ref bool ema_init) {
            double total_time = DIVS_X * time_per_div_sec;
            int visible = (int) Math.ceil (total_time * sample_rate_hz);
            int end_idx = int.min (total_len, start_idx + int.max (visible, 2));

            double vmin = double.INFINITY;
            double vmax = -double.INFINITY;
            for (int i = start_idx; i < end_idx; i++) {
                double v = samples[i] * probe_mult;
                if (v < vmin) vmin = v;
                if (v > vmax) vmax = v;
            }
            double vpp = vmax - vmin;
            double mid = (vmax + vmin) * 0.5;

            /* Estimate frequency only when signal amplitude exceeds ADC noise floor */
            double inst_freq = 0.0;
            double min_sig = double.max (0.04 * probe_mult, volts_per_div * probe_mult * 0.08);
            if (vpp > min_sig) {
                double hyst = vpp * 0.15;
                bool above = samples[start_idx] > mid;
                int first_cross = -1;
                int last_cross = -1;
                int cycles = 0;

                for (int i = start_idx + 1; i < end_idx; i++) {
                    if (!above && samples[i] > mid + hyst) {
                        above = true;
                        if (first_cross < 0) {
                            first_cross = i;
                        } else {
                            last_cross = i;
                            cycles++;
                        }
                    } else if (above && samples[i] < mid - hyst) {
                        above = false;
                    }
                }

                if (cycles >= 1 && last_cross > first_cross) {
                    double period_sec = ((double) (last_cross - first_cross) / cycles) / sample_rate_hz;
                    inst_freq = 1.0 / period_sec;
                }
            }

            /* Apply exponential moving average (EMA) unless signal jumped significantly */
            if (!ema_init || Math.fabs (vpp - ema_vpp) > volts_per_div * probe_mult * 0.5) {
                ema_vpp = vpp;
                ema_max = vmax;
                ema_min = vmin;
                ema_freq = inst_freq;
                ema_init = true;
            } else {
                const double alpha = 0.35;
                ema_vpp = alpha * vpp + (1.0 - alpha) * ema_vpp;
                ema_max = alpha * vmax + (1.0 - alpha) * ema_max;
                ema_min = alpha * vmin + (1.0 - alpha) * ema_min;
                if (inst_freq > 0.0 && ema_freq > 0.0 && Math.fabs (inst_freq - ema_freq) / ema_freq < 0.15) {
                    ema_freq = alpha * inst_freq + (1.0 - alpha) * ema_freq;
                } else {
                    ema_freq = inst_freq;
                }
            }

            string freq_str = (ema_freq > 0.0) ? format_freq (ema_freq) : "---";

            return "%s: Vpp %s | Max %s | Min %s | %s".printf (
                name, format_voltage (ema_vpp), format_voltage (ema_max), format_voltage (ema_min), freq_str
            ).replace (",", ".");
        }

        private int find_trigger_index (out bool triggered) {
            triggered = false;
            unowned double[]? src = (trigger_source == 0) ? ch1_buf : ch2_buf;
            double mult = (trigger_source == 0) ? ch1_probe_mult : ch2_probe_mult;
            if (src == null || sample_count < 4) return 0;

            double total_time = DIVS_X * time_per_div_sec;
            int needed = (int) Math.ceil (total_time * sample_rate_hz) + 1;
            int max_search = sample_count - needed;
            if (max_search <= 1) return 0;

            for (int i = 1; i < max_search; i++) {
                double prev = src[i - 1] * mult;
                double curr = src[i] * mult;
                if (trigger_rising) {
                    if (prev < trigger_level_volts && curr >= trigger_level_volts) {
                        triggered = true;
                        return i;
                    }
                } else {
                    if (prev > trigger_level_volts && curr <= trigger_level_volts) {
                        triggered = true;
                        return i;
                    }
                }
            }
            return 0;
        }

        private void draw_channel (Context cr, double[] samples, int total_len, int start_idx,
                                   double volts_per_div, double probe_mult, double offset_divs,
                                   double left, double top, double width, double height,
                                   double r, double g, double b) {
            double total_time = DIVS_X * time_per_div_sec;
            double visible_samples = total_time * sample_rate_hz;
            if (visible_samples < 1.0) visible_samples = 1.0;

            int available = total_len - start_idx;
            int count = (int) double.min (available, Math.ceil (visible_samples) + 1);
            if (count < 2) return;

            double div_h = height / DIVS_Y;
            double center_y = top + (height / 2.0) - (offset_divs * div_h);
            double px_per_volt = div_h / volts_per_div;

            cr.set_source_rgb (r, g, b);
            cr.set_line_width (1.8);

            for (int i = 0; i < count; i++) {
                double x = left + ((double) i / visible_samples) * width;
                if (x > left + width) x = left + width;
                double y = center_y - ((samples[start_idx + i] * probe_mult) * px_per_volt);
                if (i == 0) {
                    cr.move_to (x, y);
                } else {
                    cr.line_to (x, y);
                }
            }
            cr.stroke ();
        }

        private static string format_voltage (double v) {
            double abs_v = Math.fabs (v);
            if (abs_v < 0.0005) return "0.00V";
            if (abs_v < 1.0) {
                return "%.0fmV".printf (v * 1000.0).replace (",", ".");
            }
            return "%.2fV".printf (v).replace (",", ".");
        }

        private static string format_time (double sec) {
            if (sec < 0.0000001) return "0.0us";
            if (sec < 0.001) {
                return "%.1fus".printf (sec * 1e6).replace (",", ".");
            }
            return "%.2fms".printf (sec * 1e3).replace (",", ".");
        }

        private static string format_freq (double hz) {
            if (hz >= 1e6) return "%.2f MHz".printf (hz / 1e6).replace (",", ".");
            if (hz >= 1e3) return "%.2f kHz".printf (hz / 1e3).replace (",", ".");
            return "%.1f Hz".printf (hz).replace (",", ".");
        }
    }
}
