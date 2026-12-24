[CCode (cheader_filename = "hantek_engine.h")]
namespace Hantek {
    [CCode (cname = "HantekDeviceState", cprefix = "HANTEK_STATE_", has_type_id = false)]
    public enum DeviceState {
        DISCONNECTED,
        COLD_NO_FW,
        UPLOADING_FW,
        READY,
        SIMULATOR
    }

    [Compact]
    [CCode (cname = "HantekEngine", free_function = "hantek_engine_free")]
    public class Engine {
        [CCode (cname = "hantek_engine_new")]
        public Engine ();

        [CCode (cname = "hantek_engine_get_state")]
        public DeviceState get_state ();

        [CCode (cname = "hantek_engine_set_simulator")]
        public void set_simulator (bool enabled);

        [CCode (cname = "hantek_engine_is_simulator")]
        public bool is_simulator ();

        [CCode (cname = "hantek_engine_set_ch1_volts_per_div")]
        public void set_ch1_volts_per_div (double volts_per_div);

        [CCode (cname = "hantek_engine_set_ch2_volts_per_div")]
        public void set_ch2_volts_per_div (double volts_per_div);

        [CCode (cname = "hantek_engine_set_sample_rate")]
        public void set_sample_rate (double sample_rate_hz);

        [CCode (cname = "hantek_engine_calibrate_zero")]
        public bool calibrate_zero ();

        [CCode (cname = "hantek_engine_get_zero_offsets")]
        public void get_zero_offsets ([CCode (array_length = false)] double[] ch1_out,
                                      [CCode (array_length = false)] double[] ch2_out);

        [CCode (cname = "hantek_engine_set_zero_offsets")]
        public void set_zero_offsets ([CCode (array_length = false)] double[] ch1_in,
                                      [CCode (array_length = false)] double[] ch2_in);

        [CCode (cname = "hantek_engine_acquire_frame")]
        public size_t acquire_frame ([CCode (array_length = false)] double[] ch1_out,
                                     [CCode (array_length = false)] double[] ch2_out,
                                     size_t max_samples,
                                     double sample_rate_hz);
    }
}
