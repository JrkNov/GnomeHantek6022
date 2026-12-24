#ifndef HANTEK_ENGINE_H
#define HANTEK_ENGINE_H

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

typedef enum {
    HANTEK_STATE_DISCONNECTED = 0,
    HANTEK_STATE_COLD_NO_FW   = 1,
    HANTEK_STATE_UPLOADING_FW = 2,
    HANTEK_STATE_READY        = 3,
    HANTEK_STATE_SIMULATOR    = 4
} HantekDeviceState;

typedef struct HantekEngine HantekEngine;

HantekEngine *hantek_engine_new(void);
void hantek_engine_free(HantekEngine *self);

HantekDeviceState hantek_engine_get_state(HantekEngine *self);
void hantek_engine_set_simulator(HantekEngine *self, bool enabled);
bool hantek_engine_is_simulator(HantekEngine *self);

void hantek_engine_set_ch1_volts_per_div(HantekEngine *self, double volts_per_div);
void hantek_engine_set_ch2_volts_per_div(HantekEngine *self, double volts_per_div);
void hantek_engine_set_sample_rate(HantekEngine *self, double sample_rate_hz);

/* Calibration for 4 hardware gain steps: index 0=x1, 1=x2, 2=x5, 3=x10 */
bool hantek_engine_calibrate_zero(HantekEngine *self);
void hantek_engine_get_zero_offsets(HantekEngine *self, double ch1_out[4], double ch2_out[4]);
void hantek_engine_set_zero_offsets(HantekEngine *self, const double ch1_in[4], const double ch2_in[4]);

/* Copies the latest acquired frame (in Volts) in a thread-safe manner */
size_t hantek_engine_acquire_frame(HantekEngine *self,
                                   double *ch1_out,
                                   double *ch2_out,
                                   size_t max_samples,
                                   double sample_rate_hz);

#endif /* HANTEK_ENGINE_H */
