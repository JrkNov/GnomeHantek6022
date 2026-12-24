using Gtk;
using Adw;

namespace GnomeHantek {
    public class MainWindow : Adw.ApplicationWindow {
        private Hantek.Engine engine;
        private ScopeCanvas canvas;
        private Gtk.Label status_label;
        private Gtk.Paned paned;
        private Adw.ToastOverlay toast_overlay;
        private Gtk.ToggleButton run_button;
        private Gtk.DropDown rate_dd;
        private bool running = true;
        private bool updating_rate = false;
        private uint tick_timer_id = 0;

        private string export_dir;
        private string theme_pref = "system";
        private int sidebar_width = 310;
        private string config_path;
        private int ch1_probe_idx = 0;
        private int ch2_probe_idx = 0;
        private double[] cal_ch1 = { 128.0, 128.0, 128.0, 128.0 };
        private double[] cal_ch2 = { 128.0, 128.0, 128.0, 128.0 };

        private const int MIN_SIDEBAR_WIDTH = 295;
        private const int MIN_CANVAS_WIDTH = 440;
        private const int BUFFER_SIZE = 65536;
        private double[] ch1_buf;
        private double[] ch2_buf;

        private const double[] VOLT_STEPS = { 5.0, 2.0, 1.0, 0.5, 0.2, 0.1, 0.05, 0.02 };
        private const string[] VOLT_LABELS = {
            "5 V/div", "2 V/div", "1 V/div", "500 mV/div",
            "200 mV/div", "100 mV/div", "50 mV/div", "20 mV/div"
        };

        private const double[] TIME_STEPS = {
            0.00001, 0.00002, 0.00005, 0.0001, 0.0002,
            0.0005, 0.001, 0.002, 0.005, 0.01
        };
        private const string[] TIME_LABELS = {
            "10 us/div", "20 us/div", "50 us/div", "100 us/div", "200 us/div",
            "500 us/div", "1 ms/div", "2 ms/div", "5 ms/div", "10 ms/div"
        };

        private const double[] RATE_STEPS = {
            100000.0, 200000.0, 500000.0, 1000000.0,
            4000000.0, 8000000.0, 16000000.0, 24000000.0
        };
        private const string[] RATE_LABELS = {
            "100 kS/s", "200 kS/s", "500 kS/s", "1 MS/s",
            "4 MS/s", "8 MS/s", "16 MS/s", "24 MS/s"
        };

        public MainWindow (Adw.Application app) {
            Object (
                application: app,
                title: "GnomeHantek6022",
                default_width: 1200,
                default_height: 860,
                width_request: 780,
                height_request: 520
            );

            string cfg_dir = Path.build_filename (Environment.get_user_config_dir (), "gnome-hantek6022");
            DirUtils.create_with_parents (cfg_dir, 0755);
            config_path = Path.build_filename (cfg_dir, "settings.ini");

            export_dir = "";

            load_settings ();
            apply_theme (theme_pref);
            setup_actions ();

            engine = new Hantek.Engine ();
            engine.set_zero_offsets (cal_ch1, cal_ch2);
            ch1_buf = new double[BUFFER_SIZE];
            ch2_buf = new double[BUFFER_SIZE];

            var toolbar_view = new Adw.ToolbarView ();
            var header = new Adw.HeaderBar ();

            run_button = new Gtk.ToggleButton.with_label ("Run [Space]");
            run_button.tooltip_text = "Run / Stop Acquisition (Space)";
            run_button.can_focus = false;
            run_button.active = true;
            run_button.add_css_class ("suggested-action");
            run_button.toggled.connect (() => {
                running = run_button.active;
                run_button.label = running ? "Run [Space]" : "Stop [Space]";
            });
            header.pack_start (run_button);

            var export_button = new Gtk.Button.with_label ("Export PNG [F12]");
            export_button.tooltip_text = "Export Waveform as PNG (F12 or Ctrl+S)";
            export_button.can_focus = false;
            export_button.clicked.connect (on_export_png);
            header.pack_start (export_button);

            var help_button = new Gtk.Button.with_label ("Help [F11]");
            help_button.tooltip_text = "Open User Manual & Hardware Guide (F11)";
            help_button.can_focus = false;
            help_button.clicked.connect (on_show_help);
            header.pack_start (help_button);

            /* Primary App Menu */
            var menu_button = new Gtk.MenuButton ();
            menu_button.icon_name = "open-menu-symbolic";
            menu_button.tooltip_text = "Main Menu";
            menu_button.can_focus = false;
            menu_button.menu_model = build_app_menu ();
            header.pack_end (menu_button);

            var sim_switch = new Gtk.Switch ();
            sim_switch.active = true;
            sim_switch.can_focus = false;
            sim_switch.valign = Gtk.Align.CENTER;
            sim_switch.notify["active"].connect (() => {
                engine.set_ch1_volts_per_div (canvas.ch1_volts_per_div);
                engine.set_ch2_volts_per_div (canvas.ch2_volts_per_div);
                engine.set_sample_rate (canvas.sample_rate_hz);
                engine.set_simulator (sim_switch.active);
                canvas.reset_stats ();
                canvas.update_buffers (ch1_buf, ch2_buf, 0);
                canvas.queue_draw ();
                update_device_status ();
            });

            var sim_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            sim_box.append (new Gtk.Label ("Demo Signal"));
            sim_box.append (sim_switch);
            header.pack_end (sim_box);

            toolbar_view.add_top_bar (header);

            /* Resizable split view: Scope on left (auto-expands), Controls on right */
            paned = new Gtk.Paned (Gtk.Orientation.HORIZONTAL);
            paned.wide_handle = true;
            paned.resize_start_child = true;
            paned.shrink_start_child = false;
            paned.resize_end_child = false;
            paned.shrink_end_child = false;

            canvas = new ScopeCanvas ();
            canvas.width_request = MIN_CANVAS_WIDTH;
            canvas.ch1_probe_mult = (ch1_probe_idx == 1) ? 10.0 : 1.0;
            canvas.ch2_probe_mult = (ch2_probe_idx == 1) ? 10.0 : 1.0;
            paned.set_start_child (canvas);

            var scrolled = new Gtk.ScrolledWindow ();
            scrolled.hscrollbar_policy = Gtk.PolicyType.NEVER;
            scrolled.width_request = MIN_SIDEBAR_WIDTH;
            scrolled.set_child (build_sidebar ());
            paned.set_end_child (scrolled);

            toast_overlay = new Adw.ToastOverlay ();
            toast_overlay.set_child (paned);
            toolbar_view.set_content (toast_overlay);
            set_content (toolbar_view);

            this.notify["default-width"].connect (restore_paned_position);
            Idle.add (() => {
                restore_paned_position ();
                return false;
            });

            this.close_request.connect (() => {
                if (tick_timer_id > 0) {
                    Source.remove (tick_timer_id);
                    tick_timer_id = 0;
                }
                save_settings ();
                return false;
            });

            update_device_status ();
            tick_timer_id = Timeout.add (33, on_tick);
        }

        private void restore_paned_position () {
            int total_w = this.get_width ();
            if (total_w <= 0) total_w = this.default_width;
            int clamped_sidebar = sidebar_width.clamp (MIN_SIDEBAR_WIDTH, total_w - MIN_CANVAS_WIDTH);
            paned.position = total_w - clamped_sidebar;
        }

        private GLib.Menu build_app_menu () {
            var menu = new GLib.Menu ();

            var theme_menu = new GLib.Menu ();
            theme_menu.append ("Follow System", "win.theme::system");
            theme_menu.append ("Light", "win.theme::light");
            theme_menu.append ("Dark", "win.theme::dark");

            var appearance_section = new GLib.Menu ();
            appearance_section.append_submenu ("Theme", theme_menu);
            menu.append_section (null, appearance_section);

            var export_section = new GLib.Menu ();
            export_section.append ("Set Export Folder...", "win.choose-export-dir");
            menu.append_section (null, export_section);

            var about_section = new GLib.Menu ();
            about_section.append ("User Manual [F11]", "win.help");
            about_section.append ("About GnomeHantek6022", "win.about");
            menu.append_section (null, about_section);

            return menu;
        }

        private void setup_actions () {
            var theme_action = new SimpleAction.stateful (
                "theme",
                VariantType.STRING,
                new Variant.string (theme_pref)
            );
            theme_action.activate.connect ((param) => {
                if (param != null) {
                    theme_pref = param.get_string ();
                    theme_action.set_state (new Variant.string (theme_pref));
                    apply_theme (theme_pref);
                    save_settings ();
                }
            });
            this.add_action (theme_action);

            var export_dir_action = new SimpleAction ("choose-export-dir", null);
            export_dir_action.activate.connect (on_choose_export_dir);
            this.add_action (export_dir_action);

            var help_action = new SimpleAction ("help", null);
            help_action.activate.connect (on_show_help);
            this.add_action (help_action);

            var about_action = new SimpleAction ("about", null);
            about_action.activate.connect (on_show_about);
            this.add_action (about_action);

            var export_action = new SimpleAction ("export-png", null);
            export_action.activate.connect (on_export_png);
            this.add_action (export_action);

            var toggle_run_action = new SimpleAction ("toggle-run", null);
            toggle_run_action.activate.connect (() => {
                if (run_button != null) {
                    run_button.active = !run_button.active;
                }
            });
            this.add_action (toggle_run_action);

            var app = this.application;
            if (app != null) {
                app.set_accels_for_action ("win.export-png", { "<Control>s", "F12" });
                app.set_accels_for_action ("win.toggle-run", { "space" });
                app.set_accels_for_action ("win.help", { "F11" });
            }
        }

        private void apply_theme (string mode) {
            var mgr = Adw.StyleManager.get_default ();
            switch (mode) {
                case "light":
                    mgr.color_scheme = Adw.ColorScheme.FORCE_LIGHT;
                    break;
                case "dark":
                    mgr.color_scheme = Adw.ColorScheme.FORCE_DARK;
                    break;
                default:
                    mgr.color_scheme = Adw.ColorScheme.DEFAULT;
                    break;
            }
        }

        private void load_settings () {
            var kf = new KeyFile ();
            try {
                kf.load_from_file (config_path, KeyFileFlags.NONE);
                if (kf.has_key ("General", "theme")) {
                    theme_pref = kf.get_string ("General", "theme");
                }
                if (kf.has_key ("General", "export_dir")) {
                    string saved_dir = kf.get_string ("General", "export_dir");
                    if (saved_dir != "" && FileUtils.test (saved_dir, FileTest.IS_DIR)) {
                        export_dir = saved_dir;
                    }
                }
                if (kf.has_key ("Window", "sidebar_width")) {
                    sidebar_width = kf.get_integer ("Window", "sidebar_width");
                    if (sidebar_width < MIN_SIDEBAR_WIDTH) sidebar_width = MIN_SIDEBAR_WIDTH;
                }
                if (kf.has_key ("Calibration", "ch1_zero")) {
                    double[] z1 = kf.get_double_list ("Calibration", "ch1_zero");
                    if (z1.length == 4) cal_ch1 = z1;
                }
                if (kf.has_key ("Calibration", "ch2_zero")) {
                    double[] z2 = kf.get_double_list ("Calibration", "ch2_zero");
                    if (z2.length == 4) cal_ch2 = z2;
                }
                if (kf.has_key ("Probes", "ch1_probe_idx")) {
                    ch1_probe_idx = kf.get_integer ("Probes", "ch1_probe_idx").clamp (0, 1);
                }
                if (kf.has_key ("Probes", "ch2_probe_idx")) {
                    ch2_probe_idx = kf.get_integer ("Probes", "ch2_probe_idx").clamp (0, 1);
                }
            } catch (Error e) {
                /* First run or unreadable config */
            }
        }

        private void save_settings () {
            int total_w = this.get_width ();
            if (total_w > 0 && paned.position > 0) {
                int current_sb = total_w - paned.position;
                if (current_sb >= MIN_SIDEBAR_WIDTH) {
                    sidebar_width = current_sb;
                }
            }

            var kf = new KeyFile ();
            kf.set_string ("General", "theme", theme_pref);
            kf.set_string ("General", "export_dir", export_dir);
            kf.set_integer ("Window", "sidebar_width", sidebar_width);
            if (engine != null) {
                engine.get_zero_offsets (cal_ch1, cal_ch2);
            }
            kf.set_double_list ("Calibration", "ch1_zero", cal_ch1);
            kf.set_double_list ("Calibration", "ch2_zero", cal_ch2);
            kf.set_integer ("Probes", "ch1_probe_idx", ch1_probe_idx);
            kf.set_integer ("Probes", "ch2_probe_idx", ch2_probe_idx);

            try {
                FileUtils.set_contents (config_path, kf.to_data ());
            } catch (Error e) {
                warning ("Failed to save settings: %s", e.message);
            }
        }

        private void on_choose_export_dir () {
            choose_export_dir_and_maybe_save (false);
        }

        private void choose_export_dir_and_maybe_save (bool save_after) {
            var dialog = new Gtk.FileDialog ();
            dialog.title = "Select Default Export Folder";
            string start_dir = (export_dir != "" && FileUtils.test (export_dir, FileTest.IS_DIR))
                ? export_dir
                : Environment.get_home_dir ();
            dialog.initial_folder = File.new_for_path (start_dir);

            dialog.select_folder.begin (this, null, (obj, res) => {
                try {
                    var folder = dialog.select_folder.end (res);
                    if (folder != null && folder.get_path () != null) {
                        export_dir = folder.get_path ();
                        save_settings ();
                        if (save_after) {
                            perform_direct_export ();
                        } else {
                            var toast = new Adw.Toast ("Export folder set: " + export_dir);
                            toast.timeout = 2;
                            toast_overlay.add_toast (toast);
                        }
                    }
                } catch (Error e) {
                    /* Cancelled */
                }
            });
        }

        private HelpDialog? active_help = null;

        private void on_show_help () {
            if (active_help != null) {
                active_help.close ();
                active_help = null;
                return;
            }
            active_help = new HelpDialog ();
            active_help.closed.connect (() => {
                active_help = null;
            });
            active_help.present (this);
        }

        private void on_show_about () {
            var about = new Adw.AboutDialog ();
            about.application_name = "GnomeHantek6022";
            about.application_icon = "org.gnome.Hantek6022";
            about.version = "0.1.1";
            about.developer_name = "GnomeHantek6022 Contributors";
            about.license_type = Gtk.License.GPL_3_0;
            about.comments = "A native GNOME GTK4 / Libadwaita oscilloscope application for Hantek 6022BE/BL USB oscilloscopes.";
            about.present (this);
        }

        /* Ensure sample rate never causes 10 divs to exceed acquired frame size (16384) */
        private void clamp_sample_rate_for_timebase () {
            if (updating_rate) return;
            double total_time = 10.0 * canvas.time_per_div_sec;
            double max_allowed_rate = 15360.0 / total_time;
            if (canvas.sample_rate_hz > max_allowed_rate) {
                for (int i = RATE_STEPS.length - 1; i >= 0; i--) {
                    if (RATE_STEPS[i] <= max_allowed_rate) {
                        updating_rate = true;
                        rate_dd.selected = i;
                        canvas.sample_rate_hz = RATE_STEPS[i];
                        engine.set_sample_rate (canvas.sample_rate_hz);
                        updating_rate = false;
                        break;
                    }
                }
            }
        }

        private Gtk.Widget build_sidebar () {
            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            box.margin_top = 12;
            box.margin_bottom = 12;
            box.margin_start = 12;
            box.margin_end = 12;

            status_label = new Gtk.Label ("Status: Initializing...");
            status_label.xalign = 0.0f;
            status_label.wrap = true;
            box.append (status_label);

            box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));

            /* Horizontal / Timebase */
            box.append (make_section_title ("Horizontal & Sampling"));

            var time_dd = new Gtk.DropDown.from_strings (TIME_LABELS);
            time_dd.selected = 5; /* 500 us/div */
            time_dd.notify["selected"].connect (() => {
                canvas.time_per_div_sec = TIME_STEPS[time_dd.selected];
                clamp_sample_rate_for_timebase ();
                canvas.queue_draw ();
            });
            box.append (make_labeled_row ("Timebase", time_dd));

            rate_dd = new Gtk.DropDown.from_strings (RATE_LABELS);
            rate_dd.selected = 3; /* 1 MS/s */
            rate_dd.notify["selected"].connect (() => {
                canvas.sample_rate_hz = RATE_STEPS[rate_dd.selected];
                clamp_sample_rate_for_timebase ();
                engine.set_sample_rate (canvas.sample_rate_hz);
                canvas.queue_draw ();
            });
            box.append (make_labeled_row ("Sample Rate", rate_dd));

            box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));

            /* Channel 1 */
            box.append (make_section_title ("Channel 1 (Yellow)"));

            var ch1_check = new Gtk.CheckButton.with_label ("Enable CH1");
            ch1_check.active = true;
            ch1_check.toggled.connect (() => {
                canvas.ch1_enabled = ch1_check.active;
                canvas.queue_draw ();
            });
            box.append (ch1_check);

            var ch1_volt_dd = new Gtk.DropDown.from_strings (VOLT_LABELS);
            ch1_volt_dd.selected = 2; /* 1 V/div */
            ch1_volt_dd.notify["selected"].connect (() => {
                canvas.ch1_volts_per_div = VOLT_STEPS[ch1_volt_dd.selected];
                engine.set_ch1_volts_per_div (canvas.ch1_volts_per_div);
                canvas.reset_stats ();
                canvas.queue_draw ();
            });
            box.append (make_labeled_row ("Scale", ch1_volt_dd));

            var ch1_probe_dd = new Gtk.DropDown.from_strings ({ "1x", "10x" });
            ch1_probe_dd.selected = ch1_probe_idx;
            ch1_probe_dd.notify["selected"].connect (() => {
                ch1_probe_idx = (int) ch1_probe_dd.selected;
                canvas.ch1_probe_mult = (ch1_probe_idx == 1) ? 10.0 : 1.0;
                canvas.reset_stats ();
                canvas.queue_draw ();
            });
            box.append (make_labeled_row ("Probe", ch1_probe_dd));

            var ch1_off_spin = new Gtk.SpinButton.with_range (-4.0, 4.0, 0.25);
            ch1_off_spin.digits = 2;
            ch1_off_spin.value = 0.0;
            ch1_off_spin.value_changed.connect (() => {
                canvas.ch1_offset_divs = ch1_off_spin.value;
                canvas.queue_draw ();
            });
            box.append (make_spin_with_zero_row ("Offset (div)", ch1_off_spin));

            box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));

            /* Channel 2 */
            box.append (make_section_title ("Channel 2 (Cyan)"));

            var ch2_check = new Gtk.CheckButton.with_label ("Enable CH2");
            ch2_check.active = true;
            ch2_check.toggled.connect (() => {
                canvas.ch2_enabled = ch2_check.active;
                canvas.queue_draw ();
            });
            box.append (ch2_check);

            var ch2_volt_dd = new Gtk.DropDown.from_strings (VOLT_LABELS);
            ch2_volt_dd.selected = 2; /* 1 V/div */
            ch2_volt_dd.notify["selected"].connect (() => {
                canvas.ch2_volts_per_div = VOLT_STEPS[ch2_volt_dd.selected];
                engine.set_ch2_volts_per_div (canvas.ch2_volts_per_div);
                canvas.reset_stats ();
                canvas.queue_draw ();
            });
            box.append (make_labeled_row ("Scale", ch2_volt_dd));

            var ch2_probe_dd = new Gtk.DropDown.from_strings ({ "1x", "10x" });
            ch2_probe_dd.selected = ch2_probe_idx;
            ch2_probe_dd.notify["selected"].connect (() => {
                ch2_probe_idx = (int) ch2_probe_dd.selected;
                canvas.ch2_probe_mult = (ch2_probe_idx == 1) ? 10.0 : 1.0;
                canvas.reset_stats ();
                canvas.queue_draw ();
            });
            box.append (make_labeled_row ("Probe", ch2_probe_dd));

            var ch2_off_spin = new Gtk.SpinButton.with_range (-4.0, 4.0, 0.25);
            ch2_off_spin.digits = 2;
            ch2_off_spin.value = 0.0;
            ch2_off_spin.value_changed.connect (() => {
                canvas.ch2_offset_divs = ch2_off_spin.value;
                canvas.queue_draw ();
            });
            box.append (make_spin_with_zero_row ("Offset (div)", ch2_off_spin));

            box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));

            /* Trigger */
            box.append (make_section_title ("Trigger"));

            var trig_src_dd = new Gtk.DropDown.from_strings ({ "CH1", "CH2" });
            trig_src_dd.selected = 0;
            trig_src_dd.notify["selected"].connect (() => {
                canvas.trigger_source = (int) trig_src_dd.selected;
                canvas.queue_draw ();
            });
            box.append (make_labeled_row ("Source", trig_src_dd));

            var trig_edge_dd = new Gtk.DropDown.from_strings ({ "Rising", "Falling" });
            trig_edge_dd.selected = 0;
            trig_edge_dd.notify["selected"].connect (() => {
                canvas.trigger_rising = (trig_edge_dd.selected == 0);
                canvas.queue_draw ();
            });
            box.append (make_labeled_row ("Edge", trig_edge_dd));

            var trig_lvl_spin = new Gtk.SpinButton.with_range (-50.0, 50.0, 0.2);
            trig_lvl_spin.digits = 2;
            trig_lvl_spin.value = 0.0;
            trig_lvl_spin.value_changed.connect (() => {
                canvas.trigger_level_volts = trig_lvl_spin.value;
                canvas.queue_draw ();
            });
            box.append (make_spin_with_zero_row ("Level (V)", trig_lvl_spin));

            box.append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));

            var cal_btn = new Gtk.Button.with_label ("Calibrate Zero (GND)");
            cal_btn.tooltip_text = "Connect both probes to GND reference and click to calibrate 0.00V baseline";
            cal_btn.can_focus = false;
            cal_btn.clicked.connect (on_calibrate_zero);
            box.append (cal_btn);

            return box;
        }

        private static Gtk.Label make_section_title (string text) {
            var lbl = new Gtk.Label (text);
            lbl.xalign = 0.0f;
            lbl.add_css_class ("heading");
            return lbl;
        }

        private static Gtk.Widget make_labeled_row (string label_text, Gtk.Widget control) {
            var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            var lbl = new Gtk.Label (label_text);
            lbl.xalign = 0.0f;
            lbl.hexpand = true;
            row.append (lbl);
            row.append (control);
            return row;
        }

        private static Gtk.Widget make_spin_with_zero_row (string label_text, Gtk.SpinButton spin) {
            var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            var lbl = new Gtk.Label (label_text);
            lbl.xalign = 0.0f;
            lbl.hexpand = true;

            var zero_btn = new Gtk.Button.with_label ("0");
            zero_btn.tooltip_text = "Reset to 0.00";
            zero_btn.can_focus = false;
            zero_btn.add_css_class ("flat");
            zero_btn.clicked.connect (() => {
                spin.value = 0.0;
            });

            row.append (lbl);
            row.append (zero_btn);
            row.append (spin);
            return row;
        }

        private void on_calibrate_zero () {
            if (engine.calibrate_zero ()) {
                save_settings ();
                var toast = new Adw.Toast ("Zero baseline calibrated and saved");
                toast.timeout = 2;
                toast_overlay.add_toast (toast);
            } else {
                var toast = new Adw.Toast ("Connect Hantek 6022BE (Demo OFF) to calibrate");
                toast.timeout = 3;
                toast_overlay.add_toast (toast);
            }
        }

        private void on_export_png () {
            if (export_dir == "" || !FileUtils.test (export_dir, FileTest.IS_DIR)) {
                choose_export_dir_and_maybe_save (true);
                return;
            }
            perform_direct_export ();
        }

        private void perform_direct_export () {
            var now = new DateTime.now_local ();
            string timestamp = now.format ("%Y-%m-%d_%H-%M-%S");
            string filename = "hantek_capture_%s.png".printf (timestamp);
            string full_path = Path.build_filename (export_dir, filename);

            if (canvas.export_png (full_path, 1280, 720)) {
                var toast = new Adw.Toast ("Saved: " + filename);
                toast.timeout = 2;
                toast_overlay.add_toast (toast);
            } else {
                var toast = new Adw.Toast ("Failed to save PNG");
                toast.timeout = 3;
                toast_overlay.add_toast (toast);
            }
        }

        private Hantek.DeviceState last_reported_state = (Hantek.DeviceState) (-1);

        private void update_device_status () {
            var state = engine.get_state ();
            if (state == last_reported_state) return;
            last_reported_state = state;

            switch (state) {
                case Hantek.DeviceState.SIMULATOR:
                    status_label.label = "Device: Demo Simulator";
                    break;
                case Hantek.DeviceState.UPLOADING_FW:
                    status_label.label = "Device: Uploading Firmware...";
                    break;
                case Hantek.DeviceState.READY:
                    status_label.label = "Device: Hantek 6022BE Ready";
                    break;
                case Hantek.DeviceState.COLD_NO_FW:
                    status_label.label = "Device: 6022BE (Missing Firmware)";
                    break;
                default:
                    status_label.label = "Device: Disconnected";
                    break;
            }
        }

        private bool on_tick () {
            update_device_status ();
            if (running) {
                size_t count = engine.acquire_frame (ch1_buf, ch2_buf, BUFFER_SIZE, canvas.sample_rate_hz);
                if (count > 0) {
                    canvas.update_buffers (ch1_buf, ch2_buf, (int) count);
                    canvas.queue_draw ();
                }
            }
            return true;
        }
    }
}
