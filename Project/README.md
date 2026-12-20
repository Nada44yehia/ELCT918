# ELCT918 - ResNet-56 FSS INT8 FPGA Accelerator

Team 6 - Nexys 4 DDR - Artix-7 XC7A100T

## Project Overview
Hardware implementation of a structured-pruned INT8 ResNet-56 using sparse processing elements, banked BRAM, DDR2, Ethernet and UART.

## Architectures
- 16 PEs at 50 MHz: 1.2983 s per image.
- 64 PEs at 50 MHz: 0.9101 s per image.
- Both architectures passed 50/50 original hardware logit checks.

## Directory Structure
- Python: Model preparation and FPGA host scripts.
- RTL: Both PE architectures and communication modules.
- Constraints: FPGA pin and timing constraints.
- IP: Clock Wizard and DDR2 MIG configurations.
- Testbenches: RTL simulation files.
- Memory: Model parameters and reference data.
- Verification: Layer regression and independent integer verification.
- Results: Vivado reports and hardware measurements.
- Bitstreams: Hardware-tested FPGA bitstreams.
- Report: Final project report.

## Hardware Demonstration
Use Vivado 2020.1 to program the appropriate bitstream.
Install Python dependencies using python -m pip install numpy pyserial.
Run the following command from Course_Project:

    python Python/test_board_1000_images_v2.py --npz Memory/fpga_validation_1000_with_reference.npz --data-dir Memory/resnet56_all5/full_system --architecture 64PE_50MHz --clock-mhz 50 --uart COM6 --ip 192.168.1.50 --port 5005 --count 5 --output demo_64PE

Change the UART port as required. Program the corresponding bitstream before changing the architecture label.

## Implementation Notes
The top module is nexys4_ddr_fss_top.
Compile only one architecture at a time with the required communication modules and IP.
Alternative simulation models must not be compiled together.
The reset candidate is a separate experiment and is not the hardware-tested bitstream.

## Conclusion
Increasing PE parallelism improves throughput and latency at the expense of additional FPGA resources.
