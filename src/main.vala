namespace GnomeHantek {
    public class Application : Adw.Application {
        public Application () {
            Object (
                application_id: "org.gnome.Hantek6022",
                flags: ApplicationFlags.DEFAULT_FLAGS
            );
        }

        protected override void activate () {
            Intl.setlocale (LocaleCategory.NUMERIC, "C");

            var display = Gdk.Display.get_default ();
            if (display != null) {
                var icon_theme = Gtk.IconTheme.get_for_display (display);
                if (FileUtils.test ("data/org.gnome.Hantek6022.svg", FileTest.EXISTS)) {
                    icon_theme.add_search_path ("data");
                } else if (FileUtils.test ("../data/org.gnome.Hantek6022.svg", FileTest.EXISTS)) {
                    icon_theme.add_search_path ("../data");
                }
            }

            var win = this.active_window;
            if (win == null) {
                win = new MainWindow (this);
            }
            win.present ();
        }

        public static int main (string[] args) {
            Environment.set_variable ("LANGUAGE", "en", true);
            Environment.set_variable ("LC_ALL", "C.UTF-8", true);
            var app = new Application ();
            return app.run (args);
        }
    }
}
