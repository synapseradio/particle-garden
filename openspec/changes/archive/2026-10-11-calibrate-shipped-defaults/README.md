# calibrate-shipped-defaults

Settle five shipped values that were waiting on a calibration run. The SPH radius-fraction floor is derived from the shaders' 2 px pair distance floor and `INTERACTION_RADIUS_MIN`, under a static assertion. The crowding ceiling, the matrix band, the force weather waypoints and their default speed are recorded as look choices picked by ear. Also corrects two comments in `src/preset.nim` that stated the shipped fraction default as something it is not.
