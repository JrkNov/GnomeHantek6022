using Gtk;
using Adw;

namespace GnomeHantek {
    public class HelpDialog : Adw.Dialog {
        public HelpDialog () {
            Object (
                title: "User Manual &amp; Hardware Guide",
                content_width: 720,
                content_height: 640
            );

            /* Close modal dialog on F11 using Adw.Dialog's built-in ShortcutController */
            var shortcut = new Gtk.Shortcut (
                Gtk.ShortcutTrigger.parse_string ("F11"),
                new Gtk.CallbackAction ((widget, args) => {
                    this.close ();
                    return true;
                })
            );
            this.add_shortcut (shortcut);

            var toolbar_view = new Adw.ToolbarView ();
            var header = new Adw.HeaderBar ();
            toolbar_view.add_top_bar (header);

            var page = new Adw.PreferencesPage ();

            /* Section 1: Keyboard Shortcuts & Quick Actions */
            var shortcuts_group = new Adw.PreferencesGroup ();
            shortcuts_group.title = "Quick Actions &amp; Keyboard Shortcuts";
            shortcuts_group.description = "Fast one-key controls designed for hands-on probing.";

            shortcuts_group.add (make_info_row (
                "Run / Stop Acquisition  [Space]",
                "Freezes or resumes live waveform capture immediately so you can inspect transient signals."
            ));
            shortcuts_group.add (make_info_row (
                "Instant PNG Export  [F12] or [Ctrl+S]",
                "Saves a high-contrast, print-ready 1280x720 PNG screenshot on a white background with labeled axes, scales, and measurements directly to your configured export folder."
            ));
            shortcuts_group.add (make_info_row (
                "Open / Close User Manual  [F11]",
                "Toggles this built-in reference guide."
            ));
            shortcuts_group.add (make_info_row (
                "Main Menu (Top-Right)",
                "Switch between Light, Dark, or System theme, and change the default PNG export directory (persisted across restarts)."
            ));
            page.add (shortcuts_group);

            /* Section 2: Oscilloscope Controls & Display */
            var controls_group = new Adw.PreferencesGroup ();
            controls_group.title = "Oscilloscope Controls &amp; Display";
            controls_group.description = "Understanding scales, zero markers, trigger locking, and automatic readouts.";

            controls_group.add (make_info_row (
                "Channel 1 (Yellow) &amp; Channel 2 (Cyan)",
                "Each channel has its own vertical scale (20 mV/div to 5 V/div) and vertical position offset (-4.00 to +4.00 div). CH1 voltage labels appear on the left axis; CH2 voltage labels appear on the right axis."
            ));
            controls_group.add (make_info_row (
                "Probe Attenuation Multiplier  [1x / 10x]",
                "Select '10x' when using a 10:1 attenuated probe (such as 12 V automotive battery/sensor signals up to +/-50 V). Voltage axes, trigger threshold, automatic Vpp/Max/Min readouts, and PNG export labels automatically scale by 10x."
            ));
            controls_group.add (make_info_row (
                "GND Reference Markers &amp; Zero Reset [0]",
                "Colored triangles on the left (CH1) and right (CH2) borders indicate each channel's 0 V ground reference level. Click the '0' button next to any Offset or Trigger spinbox to reset it to 0.00."
            ));
            controls_group.add (make_info_row (
                "Horizontal Timebase &amp; Sample Rate",
                "The horizontal grid spans 10 divisions (10 us/div to 10 ms/div). Sample rate (100 kS/s to 24 MS/s) sets how many samples per second are captured and is automatically bounded on slow timebases so waveforms always fill the full screen width."
            ));
            controls_group.add (make_info_row (
                "Trigger System &amp; Status Badge",
                "Stabilizes repetitive waveforms by locking the start of the sweep to a Rising or Falling edge crossing Level (V) on CH1 or CH2. The bottom status badge shows TRIG'D (green) when locked or AUTO (amber) when free-running."
            ));
            controls_group.add (make_info_row (
                "Automatic Measurements",
                "Displayed below the time axis for each active channel: Peak-to-Peak voltage (Vpp), Maximum voltage (Max), Minimum voltage (Min), and estimated signal frequency."
            ));
            controls_group.add (make_info_row (
                "Zero Baseline Calibration  [Calibrate Zero (GND)]",
                "Connect both probes to the GND reference lug on the oscilloscope and click 'Calibrate Zero (GND)' to measure and save exact 0.00 V ADC baselines for all four hardware gain ranges."
            ));
            page.add (controls_group);

            /* Section 3: Hantek 6022BE Hardware & Firmware Operation */
            var hw_group = new Adw.PreferencesGroup ();
            hw_group.title = "Hantek 6022BE Hardware &amp; Firmware Architecture";
            hw_group.description = "How the oscilloscope initializes and communicates over USB.";

            hw_group.add (make_info_row (
                "1. Cold Boot &amp; RAM Firmware (VID 04b4 : PID 6022)",
                "The Hantek 6022BE uses a Cypress EZ-USB FX2LP (CY7C68013A) microcontroller without permanent Flash memory. When plugged in, it enumerates in a 'cold' bootloader state (04b4:6022) and waits for the host PC to upload firmware into its 16 KB internal RAM."
            ));
            hw_group.add (make_info_row (
                "2. USB Re-Enumeration (VID 04b5 : PID 6022)",
                "Once the firmware is loaded into RAM and the CPU is released from reset, the oscilloscope briefly disconnects from USB and re-enumerates as a 'warm' measurement device (04b5:6022) ready for high-speed Bulk IN streaming."
            ));
            hw_group.add (make_info_row (
                "3. Dual USB Y-Cable Power",
                "The secondary thin USB plug provides extra +5V power. Modern USB 3.x ports supply up to 900 mA and usually run reliably on the main plug alone; connect both plugs if using an older USB 2.0 port or unpowered hub."
            ));
            hw_group.add (make_info_row (
                "4. Input Voltage Limits &amp; DC Coupling",
                "The 6022BE hardware is permanently DC-coupled with an 8-bit ADC (AD9288) and 20 MHz analog bandwidth. Maximum safe input voltage with a 1x probe is +/-5 V (+/-50 V with a 10x attenuated probe)."
            ));
            page.add (hw_group);

            toolbar_view.set_content (page);
            set_child (toolbar_view);
        }

        private static Adw.ActionRow make_info_row (string title_text, string subtitle_text) {
            var row = new Adw.ActionRow ();
            row.title = title_text;
            row.title_lines = 1;
            row.subtitle = subtitle_text;
            row.subtitle_lines = 0;
            return row;
        }
    }
}
