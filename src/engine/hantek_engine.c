#define _POSIX_C_SOURCE 200809L
#include "hantek_engine.h"
#include <libusb-1.0/libusb.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <time.h>
#include <math.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

#define HANTEK_COLD_VID 0x04b4
#define HANTEK_WARM_VID 0x04b5
#define HANTEK_6022_PID 0x6022
#define EP_DATA_IN      0x86
#define FX2_CPUCS_ADDR  0xE600
#define FRAME_CAPACITY  65536

struct HantekEngine {
    libusb_context *usb_ctx;
    libusb_device_handle *dev_handle;

    pthread_t worker_thread;
    pthread_mutex_t lock;
    bool thread_running;

    HantekDeviceState state;
    bool simulator_enabled;
    double sim_phase;

    /* Hardware parameters */
    double ch1_v_div;
    double ch2_v_div;
    double sample_rate_hz;
    bool hw_dirty;
    bool hw_streaming;
    bool cal_requested;
    bool cal_done_ok;
    double ch1_zero_adc[4];
    double ch2_zero_adc[4];

    /* Double-buffered frame storage (written by USB thread, read by UI thread) */
    double *ready_ch1;
    double *ready_ch2;
    size_t ready_count;
};

static void sleep_ms(unsigned int ms) {
    struct timespec ts;
    ts.tv_sec = ms / 1000;
    ts.tv_nsec = (long)(ms % 1000) * 1000000L;
    nanosleep(&ts, NULL);
}

static const char *find_firmware_path(void) {
#ifdef HANTEK_FW_DEV_PATH
    if (access(HANTEK_FW_DEV_PATH, R_OK) == 0) return HANTEK_FW_DEV_PATH;
#endif
    if (access("firmware/dso6022be-firmware.hex", R_OK) == 0) return "firmware/dso6022be-firmware.hex";
    if (access("dso6022be-firmware.hex", R_OK) == 0) return "dso6022be-firmware.hex";
#ifdef HANTEK_FW_SYS_PATH
    if (access(HANTEK_FW_SYS_PATH, R_OK) == 0) return HANTEK_FW_SYS_PATH;
#endif
    return NULL;
}

static bool fx2_write_ram(libusb_device_handle *dev, uint16_t addr, const uint8_t *data, uint16_t len) {
    uint16_t offset = 0;
    while (offset < len) {
        uint16_t chunk = (len - offset > 64) ? 64 : (len - offset);
        int r = libusb_control_transfer(
            dev,
            0x40, /* Host-to-device, Vendor, Device */
            0xA0, /* Cypress FX2LP Firmware Load */
            addr + offset,
            0,
            (unsigned char *)(data + offset),
            chunk,
            1000
        );
        if (r != chunk) return false;
        offset += chunk;
    }
    return true;
}

static bool fx2_upload_ihx(libusb_device_handle *dev, const char *ihx_path) {
    FILE *f = fopen(ihx_path, "r");
    if (!f) return false;

    /* Hold 8051 CPU in reset */
    uint8_t reset = 1;
    if (!fx2_write_ram(dev, FX2_CPUCS_ADDR, &reset, 1)) {
        fclose(f);
        return false;
    }

    char line[600];
    uint8_t bytes[256];
    bool ok = true;

    while (fgets(line, sizeof(line), f)) {
        if (line[0] != ':') continue;
        unsigned int count = 0, addr = 0, type = 0;
        if (sscanf(line + 1, "%02x%04x%02x", &count, &addr, &type) != 3) {
            ok = false;
            break;
        }
        if (type == 0x01) break; /* EOF record */
        if (type != 0x00) continue;

        for (unsigned int i = 0; i < count; i++) {
            unsigned int b = 0;
            if (sscanf(line + 9 + (i * 2), "%02x", &b) != 1) {
                ok = false;
                break;
            }
            bytes[i] = (uint8_t)b;
        }
        if (!ok) break;

        if (!fx2_write_ram(dev, (uint16_t)addr, bytes, (uint16_t)count)) {
            ok = false;
            break;
        }
    }

    fclose(f);
    if (!ok) return false;

    /* Release 8051 CPU from reset -> triggers USB disconnect and re-enumeration */
    reset = 0;
    return fx2_write_ram(dev, FX2_CPUCS_ADDR, &reset, 1);
}

static int gain_code_to_index(uint8_t code) {
    switch (code) {
        case 1:  return 0; /* x1 */
        case 2:  return 1; /* x2 */
        case 5:  return 2; /* x5 */
        default: return 3; /* x10 */
    }
}

static uint8_t volts_to_gain_code(double v_div) {
    if (v_div >= 1.8) return 1;  /* 5 V/div, 2 V/div -> HW gain x1 (+/- 5.0 V) */
    if (v_div >= 0.8) return 2;  /* 1 V/div          -> HW gain x2 (+/- 2.5 V) */
    if (v_div >= 0.18) return 5; /* 500mV, 200mV/div -> HW gain x5 (+/- 1.0 V) */
    return 10;                   /* <= 100 mV/div    -> HW gain x10 (+/- 0.5 V) */
}

static double gain_code_to_halfspan_volts(uint8_t code) {
    /* Hantek 6022BE AD9288 half-span (+/- V corresponding to +/-128 counts around 0x80) */
    switch (code) {
        case 1:  return 5.00; /* HW gain x1:  +/- 5.00 V */
        case 2:  return 2.50; /* HW gain x2:  +/- 2.50 V */
        case 5:  return 2.00; /* HW stage 5 (2.5x gain): +/- 2.00 V */
        default: return 0.50; /* HW gain x10: +/- 0.50 V */
    }
}

static uint8_t rate_hz_to_code(double hz) {
    if (hz >= 20e6)  return 24;  /* 24 MS/s */
    if (hz >= 12e6)  return 16;  /* 16 MS/s */
    if (hz >= 6e6)   return 8;   /* 8 MS/s */
    if (hz >= 2e6)   return 4;   /* 4 MS/s */
    if (hz >= 750e3) return 1;   /* 1 MS/s */
    if (hz >= 350e3) return 150; /* 500 kS/s */
    if (hz >= 150e3) return 120; /* 200 kS/s */
    return 110;                  /* 100 kS/s */
}

static bool hw_send_ctrl1(libusb_device_handle *dev, uint8_t req, uint8_t val) {
    int r = libusb_control_transfer(dev, 0x40, req, 0, 0, &val, 1, 500);
    return r == 1;
}

static bool hw_send_ctrl2(libusb_device_handle *dev, uint8_t req, uint8_t b0, uint8_t b1) {
    uint8_t buf[2] = { b0, b1 };
    int r = libusb_control_transfer(dev, 0x40, req, 0, 0, buf, 2, 500);
    return r == 2;
}

static void hw_disconnect(HantekEngine *self) {
    if (self->dev_handle) {
        if (self->hw_streaming) {
            hw_send_ctrl1(self->dev_handle, 0xE3, 0x00); /* 0x00 = STOP */
            self->hw_streaming = false;
        }
        libusb_release_interface(self->dev_handle, 0);
        libusb_close(self->dev_handle);
        self->dev_handle = NULL;
    }
}

static void *usb_worker_main(void *arg) {
    HantekEngine *self = (HantekEngine *)arg;
    const size_t raw_bytes = FRAME_CAPACITY * 2;
    uint8_t *raw_buf = malloc(raw_bytes);
    double *tmp_ch1 = malloc(FRAME_CAPACITY * sizeof(double));
    double *tmp_ch2 = malloc(FRAME_CAPACITY * sizeof(double));

    if (!raw_buf || !tmp_ch1 || !tmp_ch2) {
        free(raw_buf);
        free(tmp_ch1);
        free(tmp_ch2);
        return NULL;
    }

    while (self->thread_running) {
        pthread_mutex_lock(&self->lock);
        bool sim = self->simulator_enabled;
        double ch1_v = self->ch1_v_div;
        double ch2_v = self->ch2_v_div;
        double rate = self->sample_rate_hz;
        bool dirty = self->hw_dirty;
        pthread_mutex_unlock(&self->lock);

        if (sim) {
            hw_disconnect(self);
            pthread_mutex_lock(&self->lock);
            self->state = HANTEK_STATE_SIMULATOR;
            pthread_mutex_unlock(&self->lock);
            sleep_ms(50);
            continue;
        }

        if (!self->usb_ctx) {
            sleep_ms(200);
            continue;
        }

        /* 1. Try connecting to warm device (04b5:6022) if not open */
        if (!self->dev_handle) {
            libusb_device_handle *warm = libusb_open_device_with_vid_pid(
                self->usb_ctx, HANTEK_WARM_VID, HANTEK_6022_PID);
            if (warm) {
                if (libusb_claim_interface(warm, 0) == 0) {
                    self->dev_handle = warm;
                    dirty = true;
                    pthread_mutex_lock(&self->lock);
                    self->state = HANTEK_STATE_READY;
                    pthread_mutex_unlock(&self->lock);
                } else {
                    libusb_close(warm);
                }
            } else {
                /* 2. Check for cold bootloader device (04b4:6022) and upload firmware */
                libusb_device_handle *cold = libusb_open_device_with_vid_pid(
                    self->usb_ctx, HANTEK_COLD_VID, HANTEK_6022_PID);
                if (cold) {
                    const char *fw_path = find_firmware_path();
                    pthread_mutex_lock(&self->lock);
                    self->state = fw_path ? HANTEK_STATE_UPLOADING_FW : HANTEK_STATE_COLD_NO_FW;
                    pthread_mutex_unlock(&self->lock);

                    if (fw_path && fx2_upload_ihx(cold, fw_path)) {
                        libusb_close(cold);
                        /* Wait up to 3 seconds for Linux USB re-enumeration */
                        for (int tries = 0; tries < 30 && self->thread_running; tries++) {
                            sleep_ms(100);
                            warm = libusb_open_device_with_vid_pid(
                                self->usb_ctx, HANTEK_WARM_VID, HANTEK_6022_PID);
                            if (warm) {
                                libusb_close(warm);
                                break;
                            }
                        }
                        continue;
                    } else {
                        libusb_close(cold);
                    }
                } else {
                    pthread_mutex_lock(&self->lock);
                    self->state = HANTEK_STATE_DISCONNECTED;
                    pthread_mutex_unlock(&self->lock);
                }
                sleep_ms(250);
                continue;
            }
        }

        /* Handle multi-gain zero calibration sweep when requested by UI */
        pthread_mutex_lock(&self->lock);
        bool do_cal = self->cal_requested;
        pthread_mutex_unlock(&self->lock);

        if (do_cal && self->dev_handle) {
            const uint8_t gains[4] = { 1, 2, 5, 10 };
            bool all_ok = true;
            double new_z1[4] = { 128.0, 128.0, 128.0, 128.0 };
            double new_z2[4] = { 128.0, 128.0, 128.0, 128.0 };

            for (int gi = 0; gi < 4; gi++) {
                if (self->hw_streaming) {
                    hw_send_ctrl1(self->dev_handle, 0xE3, 0x00);
                    self->hw_streaming = false;
                    sleep_ms(10);
                }
                libusb_clear_halt(self->dev_handle, EP_DATA_IN);

                bool step_ok = hw_send_ctrl1(self->dev_handle, 0xE4, 2) &&
                               hw_send_ctrl2(self->dev_handle, 0xE0, gains[gi], 0) &&
                               hw_send_ctrl2(self->dev_handle, 0xE1, gains[gi], 0) &&
                               hw_send_ctrl2(self->dev_handle, 0xE2, 1, 0) && /* 1 MS/s */
                               hw_send_ctrl1(self->dev_handle, 0xE3, 0x01);
                if (!step_ok) {
                    all_ok = false;
                    break;
                }
                self->hw_streaming = true;

                int xfer = 0;
                /* Discard first 2048 bytes, then capture 8192 bytes (4096 samples/ch) */
                libusb_bulk_transfer(self->dev_handle, EP_DATA_IN, raw_buf, 2048, &xfer, 150);
                int got = 0;
                int r = libusb_bulk_transfer(self->dev_handle, EP_DATA_IN, raw_buf, 8192, &got, 250);
                if (r != 0 || got < 512) {
                    all_ok = false;
                    break;
                }

                size_t n = (size_t)(got / 2);
                double sum1 = 0.0, sum2 = 0.0;
                for (size_t k = 0; k < n; k++) {
                    sum1 += (double)raw_buf[k * 2];
                    sum2 += (double)raw_buf[k * 2 + 1];
                }
                new_z1[gi] = sum1 / (double)n;
                new_z2[gi] = sum2 / (double)n;
            }

            pthread_mutex_lock(&self->lock);
            if (all_ok) {
                for (int gi = 0; gi < 4; gi++) {
                    self->ch1_zero_adc[gi] = new_z1[gi];
                    self->ch2_zero_adc[gi] = new_z2[gi];
                }
            }
            self->cal_done_ok = all_ok;
            self->cal_requested = false;
            self->hw_dirty = true;
            pthread_mutex_unlock(&self->lock);
            continue;
        }

        /* 3. Apply pending gain/samplerate settings and start capture */
        uint8_t g1 = volts_to_gain_code(ch1_v);
        uint8_t g2 = volts_to_gain_code(ch2_v);
        uint8_t rc = rate_hz_to_code(rate);

        if (dirty || !self->hw_streaming) {
            /* Cleanly stop active capture before changing gain or sample rate */
            if (self->hw_streaming) {
                hw_send_ctrl1(self->dev_handle, 0xE3, 0x00); /* STOP */
                self->hw_streaming = false;
                sleep_ms(10);
            }
            libusb_clear_halt(self->dev_handle, EP_DATA_IN);

            bool ok = hw_send_ctrl1(self->dev_handle, 0xE4, 2) &&     /* 2 channels (CH1 + CH2) */
                      hw_send_ctrl2(self->dev_handle, 0xE0, g1, 0) && /* CH1 gain (2 bytes) */
                      hw_send_ctrl2(self->dev_handle, 0xE1, g2, 0) && /* CH2 gain (2 bytes) */
                      hw_send_ctrl2(self->dev_handle, 0xE2, rc, 0) && /* Sample rate (2 bytes) */
                      hw_send_ctrl1(self->dev_handle, 0xE6, 1) &&     /* Calibration output = 1 kHz */
                      hw_send_ctrl1(self->dev_handle, 0xE3, 0x01);    /* START sampling */

            if (!ok) {
                hw_disconnect(self);
                continue;
            }
            self->hw_streaming = true;

            /* Discard initial 2048 unstable bytes after stream start */
            int dummy_xfer = 0;
            libusb_bulk_transfer(self->dev_handle, EP_DATA_IN, raw_buf, 2048, &dummy_xfer, 100);

            pthread_mutex_lock(&self->lock);
            self->hw_dirty = false;
            pthread_mutex_unlock(&self->lock);
        }

        /* 4. Accumulate consecutive USB packets from EP6 Bulk IN (0x86), aborting early if settings change */
        const size_t target_samples = 16384;
        size_t total_bytes = 0;
        bool usb_error = false;

        while (total_bytes < target_samples * 2 && self->thread_running) {
            pthread_mutex_lock(&self->lock);
            bool abort_read = self->hw_dirty || self->simulator_enabled;
            pthread_mutex_unlock(&self->lock);
            if (abort_read) break;

            int transferred = 0;
            int chunk_req = (int)((target_samples * 2) - total_bytes);
            if (chunk_req > 16384) chunk_req = 16384;

            int r = libusb_bulk_transfer(self->dev_handle, EP_DATA_IN,
                                         raw_buf + total_bytes, chunk_req, &transferred, 150);
            if (transferred > 0) {
                /* Ensure even byte alignment so CH1/CH2 never swap */
                total_bytes += (size_t)(transferred & ~1);
            }
            if (r != 0) {
                if (r == LIBUSB_ERROR_PIPE) {
                    libusb_clear_halt(self->dev_handle, EP_DATA_IN);
                } else if (r == LIBUSB_ERROR_NO_DEVICE || r == LIBUSB_ERROR_IO) {
                    hw_disconnect(self);
                    usb_error = true;
                }
                break;
            }
        }

        if (usb_error || total_bytes < 64) {
            sleep_ms(20);
            continue;
        }

        size_t samples = total_bytes / 2;
        if (samples > FRAME_CAPACITY) samples = FRAME_CAPACITY;

        double fs1 = gain_code_to_halfspan_volts(g1);
        double fs2 = gain_code_to_halfspan_volts(g2);
        int idx1 = gain_code_to_index(g1);
        int idx2 = gain_code_to_index(g2);

        pthread_mutex_lock(&self->lock);
        double z1 = self->ch1_zero_adc[idx1];
        double z2 = self->ch2_zero_adc[idx2];
        pthread_mutex_unlock(&self->lock);

        for (size_t i = 0; i < samples; i++) {
            double norm1 = ((double)raw_buf[i * 2] - z1) / 128.0;
            double norm2 = ((double)raw_buf[i * 2 + 1] - z2) / 128.0;
            tmp_ch1[i] = norm1 * fs1;
            tmp_ch2[i] = norm2 * fs2;
        }

        pthread_mutex_lock(&self->lock);
        memcpy(self->ready_ch1, tmp_ch1, samples * sizeof(double));
        memcpy(self->ready_ch2, tmp_ch2, samples * sizeof(double));
        self->ready_count = samples;
        pthread_mutex_unlock(&self->lock);
    }

    hw_disconnect(self);
    free(raw_buf);
    free(tmp_ch1);
    free(tmp_ch2);
    return NULL;
}

HantekEngine *hantek_engine_new(void) {
    HantekEngine *self = calloc(1, sizeof(HantekEngine));
    if (!self) return NULL;

    self->ready_ch1 = calloc(FRAME_CAPACITY, sizeof(double));
    self->ready_ch2 = calloc(FRAME_CAPACITY, sizeof(double));
    if (!self->ready_ch1 || !self->ready_ch2) {
        free(self->ready_ch1);
        free(self->ready_ch2);
        free(self);
        return NULL;
    }

    if (libusb_init(&self->usb_ctx) < 0) {
        self->usb_ctx = NULL;
    }

    pthread_mutex_init(&self->lock, NULL);
    self->state = HANTEK_STATE_SIMULATOR;
    self->simulator_enabled = true;
    self->sim_phase = 0.0;
    self->ch1_v_div = 1.0;
    self->ch2_v_div = 1.0;
    self->sample_rate_hz = 1000000.0;
    self->hw_dirty = true;
    for (int i = 0; i < 4; i++) {
        self->ch1_zero_adc[i] = 128.0;
        self->ch2_zero_adc[i] = 128.0;
    }

    self->thread_running = true;
    pthread_create(&self->worker_thread, NULL, usb_worker_main, self);

    return self;
}

void hantek_engine_free(HantekEngine *self) {
    if (!self) return;
    self->thread_running = false;
    pthread_join(self->worker_thread, NULL);
    pthread_mutex_destroy(&self->lock);

    if (self->usb_ctx) {
        libusb_exit(self->usb_ctx);
    }
    free(self->ready_ch1);
    free(self->ready_ch2);
    free(self);
}

HantekDeviceState hantek_engine_get_state(HantekEngine *self) {
    if (!self) return HANTEK_STATE_DISCONNECTED;
    pthread_mutex_lock(&self->lock);
    HantekDeviceState st = self->state;
    pthread_mutex_unlock(&self->lock);
    return st;
}

void hantek_engine_set_simulator(HantekEngine *self, bool enabled) {
    if (!self) return;
    pthread_mutex_lock(&self->lock);
    self->simulator_enabled = enabled;
    self->ready_count = 0;
    self->hw_dirty = true;
    if (enabled) self->state = HANTEK_STATE_SIMULATOR;
    pthread_mutex_unlock(&self->lock);
}

bool hantek_engine_is_simulator(HantekEngine *self) {
    if (!self) return false;
    pthread_mutex_lock(&self->lock);
    bool sim = self->simulator_enabled;
    pthread_mutex_unlock(&self->lock);
    return sim;
}

void hantek_engine_set_ch1_volts_per_div(HantekEngine *self, double volts_per_div) {
    if (!self) return;
    pthread_mutex_lock(&self->lock);
    self->ch1_v_div = volts_per_div;
    self->hw_dirty = true;
    pthread_mutex_unlock(&self->lock);
}

void hantek_engine_set_ch2_volts_per_div(HantekEngine *self, double volts_per_div) {
    if (!self) return;
    pthread_mutex_lock(&self->lock);
    self->ch2_v_div = volts_per_div;
    self->hw_dirty = true;
    pthread_mutex_unlock(&self->lock);
}

void hantek_engine_set_sample_rate(HantekEngine *self, double sample_rate_hz) {
    if (!self) return;
    pthread_mutex_lock(&self->lock);
    self->sample_rate_hz = sample_rate_hz;
    self->hw_dirty = true;
    pthread_mutex_unlock(&self->lock);
}

size_t hantek_engine_acquire_frame(HantekEngine *self,
                                   double *ch1_out,
                                   double *ch2_out,
                                   size_t max_samples,
                                   double sample_rate_hz) {
    if (!self || !ch1_out || !ch2_out || max_samples == 0) return 0;

    pthread_mutex_lock(&self->lock);
    bool sim = self->simulator_enabled;
    pthread_mutex_unlock(&self->lock);

    if (sim) {
        const double freq = 1000.0;
        const double dt = 1.0 / sample_rate_hz;

        for (size_t i = 0; i < max_samples; i++) {
            double t = self->sim_phase + (double)i * dt;
            double angle = 2.0 * M_PI * freq * t;
            ch1_out[i] = 1.0 * sin(angle);
            ch2_out[i] = (sin(angle) >= 0.0) ? 1.65 : -1.65;
        }

        self->sim_phase += 0.00004;
        if (self->sim_phase > 1.0) self->sim_phase -= 1.0;
        return max_samples;
    }

    size_t copied = 0;
    pthread_mutex_lock(&self->lock);
    if (self->ready_count > 0) {
        copied = (self->ready_count < max_samples) ? self->ready_count : max_samples;
        memcpy(ch1_out, self->ready_ch1, copied * sizeof(double));
        memcpy(ch2_out, self->ready_ch2, copied * sizeof(double));
    }
    pthread_mutex_unlock(&self->lock);

    return copied;
}

bool hantek_engine_calibrate_zero(HantekEngine *self) {
    if (!self) return false;
    pthread_mutex_lock(&self->lock);
    if (self->simulator_enabled || self->state != HANTEK_STATE_READY) {
        pthread_mutex_unlock(&self->lock);
        return false;
    }
    self->cal_done_ok = false;
    self->cal_requested = true;
    pthread_mutex_unlock(&self->lock);

    for (int i = 0; i < 40; i++) {
        sleep_ms(25);
        pthread_mutex_lock(&self->lock);
        bool done = !self->cal_requested;
        bool ok = self->cal_done_ok;
        pthread_mutex_unlock(&self->lock);
        if (done) return ok;
    }
    return false;
}

void hantek_engine_get_zero_offsets(HantekEngine *self, double ch1_out[4], double ch2_out[4]) {
    if (!self) return;
    pthread_mutex_lock(&self->lock);
    for (int i = 0; i < 4; i++) {
        if (ch1_out) ch1_out[i] = self->ch1_zero_adc[i];
        if (ch2_out) ch2_out[i] = self->ch2_zero_adc[i];
    }
    pthread_mutex_unlock(&self->lock);
}

void hantek_engine_set_zero_offsets(HantekEngine *self, const double ch1_in[4], const double ch2_in[4]) {
    if (!self) return;
    pthread_mutex_lock(&self->lock);
    for (int i = 0; i < 4; i++) {
        if (ch1_in) self->ch1_zero_adc[i] = ch1_in[i];
        if (ch2_in) self->ch2_zero_adc[i] = ch2_in[i];
    }
    pthread_mutex_unlock(&self->lock);
}
