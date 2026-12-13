/*
   FPGA video arcade firmware, 4-game version (arcade/video4). Same as ../../video/fw/videofw.c plus:
   - Selecting an FPGA (vendor command 0x51, ZTEX's select_fpga) resets the EP2 FIFO between the
     deselect and the select (PRE_FPGA_SELECT hook), so no bytes of the old FPGA's frame are left.
   Base: FPGA video arcade firmware for ZTEX USB-FPGA Module 1.15y (based on ZTEX's intraffic example).
   - EP2 IN: 8-bit slave FIFO with AUTOIN. The selected FPGA writes terminal output into it.
   - Vendor command 0x60: start streaming (configure the FIFO, give the FPGA a reset pulse on PA7).
   - Vendor command 0x61: key press. wValue is put on port C (bit 7 = toggle, bits 6..0 = key).
   No FPGA configuration is done with this firmware: high-speed config is broken in SDCC 4.0
   builds, so the host configures the FPGAs with ZTEX's shipped firmware first (see docs/index.html, section 8.1).

   Modified from intraffic.c ("example showing how the EZ-USB FIFO interface is used on ZTEX USB-FPGA
   Module 1.15y and 1.15y2"), Copyright (C) 2009-2014 ZTEX GmbH, http://www.ztex.de.
   Changes: 8-bit FIFO started by a vendor command, key input on port C, no FPGA configuration, FIFO reset on FPGA select.

   This program is free software; you can redistribute it and/or modify it under the terms of the
   GNU General Public License version 3 as published by the Free Software Foundation.
   This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without
   even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
   General Public License (LICENSE at the root of this repository) for more details.
*/
#include[ztex-conf.h]
#include[ztex-utils.h]

// endpoint 2: in, quad buffered, 512 bytes, interface 0
EP_CONFIG(2,0,BULK,IN,512,4);

IDENTITY_UFM_1_15Y(10.15.0.0,0);
#define[PRODUCT_STRING]["FPGA video arcade4 UFM 1.15y"]

__xdata unsigned char streaming;		// set by 0x60; until then selecting doesn't touch the FIFO

// runs inside select_fpga(), while no FPGA is selected
#define[PRE_FPGA_SELECT][PRE_FPGA_SELECT
	if ( streaming ) {
	    FIFORESET = 0x80;
	    SYNCDELAY;
	    FIFORESET = 2;
	    SYNCDELAY;
	    FIFORESET = 0x00;
	    SYNCDELAY;
	}
]

ADD_EP0_VENDOR_COMMAND((0x60,,
	IOA7 = 1;				// FPGA reset on
	OEA |= bmBIT7;
	IOC = 0;				// key port idle
	OEC = 255;

	EP2CS &= ~bmBIT0;			// clear stall bit
	REVCTL = 0x1;
	SYNCDELAY;
	IFCONFIG = bmBIT7 | bmBIT5 | 3;		// internal IFCLK 30 MHz, drive IFCLK pin, slave FIFO
	SYNCDELAY;
	EP2FIFOCFG = bmBIT3;			// AUTOIN, 8 bit
	SYNCDELAY;
	EP2AUTOINLENH = 2;			// 512 byte packets
	SYNCDELAY;
	EP2AUTOINLENL = 0;
	SYNCDELAY;
	FIFORESET = 0x80;
	SYNCDELAY;
	FIFORESET = 2;
	SYNCDELAY;
	FIFORESET = 0x00;
	SYNCDELAY;
	FIFOPINPOLAR = 0;			// active low flags, SLWR, PKTEND
	SYNCDELAY;
	PINFLAGSAB = 0;				// indexed: FLAGB = full flag of the FIFOADR-selected FIFO
	SYNCDELAY;
	PINFLAGSCD = 0;
	SYNCDELAY;

	IOA7 = 0;				// FPGA reset off
	streaming = 1;
,,
	NOP;
));;

ADD_EP0_VENDOR_COMMAND((0x61,,
	IOC = SETUPDAT[2];
,,
	NOP;
));;

#include[ztex.h]

void main(void)
{
    streaming = 0;
    init_USB();
    while (1) {
    }
}
