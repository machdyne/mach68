/* mach65 -- the controllers from USB: keyboards and game pads. Sources: none but our own code. */
#ifndef M65_PADS_H
#define M65_PADS_H
void pads_init(void);
/* call often: serves USB, and passes what the keyboards and pads say to the machine and the menu */
void pads_step(void);

#include "hidpad.h"
/* the settings' view of the pads (n 0 or 1): what pad it is and its
   mapping now (kept: 1 if from the card, 0 the default), 0 if none */
int pads_pad(int n, uint16_t *vid, uint16_t *pid, padmap_t *map, int *kept, const hidpad_t **lay);
/* its inputs now (hidpad.h's HIDIN_ bits) */
int pads_inputs(int n, uint32_t *in);
/* choose every pad's mapping again (after the settings changed) */
void pads_remap(void);
#endif
