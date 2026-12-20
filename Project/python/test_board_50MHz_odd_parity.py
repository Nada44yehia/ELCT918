#!/usr/bin/env python3
"""
Nexys 4 DDR ResNet-56 FSS Hardware Verification & Benchmarking Script
- Packs all 58 fss_record_map records (437,308 x 16-bit words) from golden .mem files
- Streams model parameters and 5 CIFAR-10 images to DDR2 via UDP (port 5005)
- Orchestrates inference over USB-UART (115200 baud) and verifies all 50 INT32 logits
"""

import argparse
import os
import socket
import struct
import time
import numpy as np
import serial

# ============================================================================
# 1. Protocol Constants (Matching nexys4_ddr_fss_top.sv)
# ============================================================================
OP_NOP      = 0x00
OP_PING     = 0x01
OP_RESET    = 0x02
OP_STATUS   = 0x03
OP_LOAD_DDR = 0x13
OP_SET_IMG  = 0x14
OP_RUN      = 0x20
OP_RESULT   = 0x21

ACK         = 0x06
ERR         = 0x15
PING_REPLY  = 0xAA

DDR_PARAM_BASE = 0x0000_0000
DDR_IMG_BASE   = 0x0010_0000
IMG_WORDS      = 1536          # 3072 bytes (32x32x3 INT8) = 1536 x 16-bit words
UDP_MAX_BYTES  = 1468          # Even byte count <= 1472 (MTU-safe)
CLK_FREQ_HZ    = 50_000_000   # 50 MHz system clock

CIFAR10_CLASSES = [
    "airplane", "automobile", "bird", "cat", "deer",
    "dog", "frog", "horse", "ship", "truck"
]

# ============================================================================
# 2. Exact fss_record_map Table (58 Records: id 0..57)
#    Tuple: (id, name, base_word, word_count, weights, biases, mults, extras)
# ============================================================================
RECORD_MAP = [
    (0,  "stem",                 0,      320,   256,   16, 16, 0),
    (1,  "layer1.0.conv1",       320,    1348,  1280,  16, 16, 2),
    (2,  "layer1.0.conv2",       1668,   1346,  1280,  16, 16, 1),
    (3,  "layer1.1.conv1",       3014,   1348,  1280,  16, 16, 2),
    (4,  "layer1.1.conv2",       4362,   1346,  1280,  16, 16, 1),
    (5,  "layer1.2.conv1",       5708,   1348,  1280,  16, 16, 2),
    (6,  "layer1.2.conv2",       7056,   1346,  1280,  16, 16, 1),
    (7,  "layer1.3.conv1",       8402,   1348,  1280,  16, 16, 2),
    (8,  "layer1.3.conv2",       9750,   1346,  1280,  16, 16, 1),
    (9,  "layer1.4.conv1",       11096,  1348,  1280,  16, 16, 2),
    (10, "layer1.4.conv2",       12444,  1346,  1280,  16, 16, 1),
    (11, "layer1.5.conv1",       13790,  1348,  1280,  16, 16, 2),
    (12, "layer1.5.conv2",       15138,  1346,  1280,  16, 16, 1),
    (13, "layer1.6.conv1",       16484,  1348,  1280,  16, 16, 2),
    (14, "layer1.6.conv2",       17832,  1346,  1280,  16, 16, 1),
    (15, "layer1.7.conv1",       19178,  1348,  1280,  16, 16, 2),
    (16, "layer1.7.conv2",       20526,  1346,  1280,  16, 16, 1),
    (17, "layer1.8.conv1",       21872,  1348,  1280,  16, 16, 2),
    (18, "layer1.8.conv2",       23220,  1346,  1280,  16, 16, 1),
    (19, "layer2.0.conv1",       24566,  2692,  2560,  32, 32, 2),
    (20, "layer2.0.conv2",       27258,  4738,  4608,  32, 32, 1),
    (21, "layer2.0.projection",  31996,  642,   512,   32, 32, 1),
    (22, "layer2.1.conv1",       32638,  4740,  4608,  32, 32, 2),
    (23, "layer2.1.conv2",       37378,  4738,  4608,  32, 32, 1),
    (24, "layer2.2.conv1",       42116,  4740,  4608,  32, 32, 2),
    (25, "layer2.2.conv2",       46856,  4738,  4608,  32, 32, 1),
    (26, "layer2.3.conv1",       51594,  4740,  4608,  32, 32, 2),
    (27, "layer2.3.conv2",       56334,  4738,  4608,  32, 32, 1),
    (28, "layer2.4.conv1",       61072,  4740,  4608,  32, 32, 2),
    (29, "layer2.4.conv2",       65812,  4738,  4608,  32, 32, 1),
    (30, "layer2.5.conv1",       70550,  4740,  4608,  32, 32, 2),
    (31, "layer2.5.conv2",       75290,  4738,  4608,  32, 32, 1),
    (32, "layer2.6.conv1",       80028,  4740,  4608,  32, 32, 2),
    (33, "layer2.6.conv2",       84768,  4738,  4608,  32, 32, 1),
    (34, "layer2.7.conv1",       89506,  4740,  4608,  32, 32, 2),
    (35, "layer2.7.conv2",       94246,  4738,  4608,  32, 32, 1),
    (36, "layer2.8.conv1",       98984,  4740,  4608,  32, 32, 2),
    (37, "layer2.8.conv2",       103724, 4738,  4608,  32, 32, 1),
    (38, "layer3.0.conv1",       108462, 9476,  9216,  64, 64, 2),
    (39, "layer3.0.conv2",       117938, 18690, 18432, 64, 64, 1),
    (40, "layer3.0.projection",  136628, 1282,  1024,  64, 64, 1),
    (41, "layer3.1.conv1",       137910, 18692, 18432, 64, 64, 2),
    (42, "layer3.1.conv2",       156602, 18690, 18432, 64, 64, 1),
    (43, "layer3.2.conv1",       175292, 18692, 18432, 64, 64, 2),
    (44, "layer3.2.conv2",       193984, 18690, 18432, 64, 64, 1),
    (45, "layer3.3.conv1",       212674, 18692, 18432, 64, 64, 2),
    (46, "layer3.3.conv2",       231366, 18690, 18432, 64, 64, 1),
    (47, "layer3.4.conv1",       250056, 18692, 18432, 64, 64, 2),
    (48, "layer3.4.conv2",       268748, 18690, 18432, 64, 64, 1),
    (49, "layer3.5.conv1",       287438, 18692, 18432, 64, 64, 2),
    (50, "layer3.5.conv2",       306130, 18690, 18432, 64, 64, 1),
    (51, "layer3.6.conv1",       324820, 18692, 18432, 64, 64, 2),
    (52, "layer3.6.conv2",       343512, 18690, 18432, 64, 64, 1),
    (53, "layer3.7.conv1",       362202, 18692, 18432, 64, 64, 2),
    (54, "layer3.7.conv2",       380894, 18690, 18432, 64, 64, 1),
    (55, "layer3.8.conv1",       399584, 18692, 18432, 64, 64, 2),
    (56, "layer3.8.conv2",       418276, 18690, 18432, 64, 64, 1),
    (57, "fc",                   436966, 342,   320,   10, 0,  1),
]
TOTAL_PARAM_WORDS = 436966 + 342  # 437,308 x 16-bit words


# ============================================================================
# 3. .mem File Readers & DDR2 Record Packer
# ============================================================================
def read_mem_hex(path: str, signed_bits: int = 0) -> list[int]:
    """Read a Verilog $readmemh file, ignoring // comments and @addresses."""
    values = []

    with open(path, "r", encoding="utf-8") as mem_file:
        for line in mem_file:
            line = line.split("//", 1)[0].strip()
            if not line:
                continue

            for token in line.split():
                if token.startswith("@"):
                    # Address directives are intentionally ignored, as in
                    # the original script. The file is read as a value stream.
                    continue

                value = int(token, 16)
                if signed_bits and (value & (1 << (signed_bits - 1))):
                    value -= 1 << signed_bits
                values.append(value)

    return values


def _check_slice(name: str, values: list[int], expected: int) -> None:
    """Raise a useful error if a requested record slice is incomplete."""
    if len(values) != expected:
        raise ValueError(
            f"{name}: expected {expected} values, but found {len(values)}"
        )


def pack_ddr_records(data_dir: str) -> bytes:
    """
    Pack all 58 records into a little-endian 16-bit-word byte stream.

    Record format, matching the comments in the original RTL interface:
      - weights/indices: one 16-bit word per entry:
            {5'd0, index[2:0], weight[7:0]}
      - biases, multipliers, extras: 32-bit values, low 16-bit word first.
    """
    # Load engine memories from the golden export directory.
    eng0_w = read_mem_hex(os.path.join(data_dir, "eng0_weights.mem"))
    eng0_i = read_mem_hex(os.path.join(data_dir, "eng0_indices.mem"))
    eng0_b = read_mem_hex(os.path.join(data_dir, "eng0_bias.mem"))

    eng1_w = read_mem_hex(os.path.join(data_dir, "eng1_weights.mem"))
    eng1_i = read_mem_hex(os.path.join(data_dir, "eng1_indices.mem"))
    eng1_b = read_mem_hex(os.path.join(data_dir, "eng1_bias.mem"))

    eng2_w = read_mem_hex(os.path.join(data_dir, "eng2_weights.mem"))
    eng2_i = read_mem_hex(os.path.join(data_dir, "eng2_indices.mem"))
    eng2_b = read_mem_hex(os.path.join(data_dir, "eng2_bias.mem"))

    fc_w = read_mem_hex(os.path.join(data_dir, "fc_weights.mem"))
    fc_i = read_mem_hex(os.path.join(data_dir, "fc_indices.mem"))
    fc_b = read_mem_hex(os.path.join(data_dir, "fc_bias.mem"))

    stem_mult = read_mem_hex(os.path.join(data_dir, "stem_mult.mem"))
    conv1_mult = read_mem_hex(os.path.join(data_dir, "block_conv1_mult.mem"))
    main_mult = read_mem_hex(os.path.join(data_dir, "block_main_mult.mem"))
    proj_sc_mult = read_mem_hex(os.path.join(data_dir, "proj_shortcut_mult.mem"))
    proj_in_mult = read_mem_hex(os.path.join(data_dir, "proj_in_mult.mem"))
    id_sc_mult = read_mem_hex(os.path.join(data_dir, "block_id_shortcut_mult.mem"))
    in_req_mult = read_mem_hex(os.path.join(data_dir, "block_in_requant_mult.mem"))
    in_req_en = read_mem_hex(os.path.join(data_dir, "block_in_requant_en.mem"))

    gap_values = read_mem_hex(os.path.join(data_dir, "gap_mult.mem"))
    _check_slice("gap_mult.mem", gap_values, 1)
    gap_mult = gap_values[0]

    # Cursors into the concatenated engine arrays.
    e0_w_ptr = e0_b_ptr = 0
    e1_w_ptr = e1_b_ptr = 0
    e2_w_ptr = e2_b_ptr = 0

    words_u16: list[int] = []

    for rid, name, base, count, nw, nb, nm, ne in RECORD_MAP:
        if len(words_u16) != base:
            raise ValueError(
                f"Record alignment error at record {rid} ({name}): "
                f"expected base word {base}, got {len(words_u16)}"
            )

        if rid == 0:  # Stem.
            w_slice = eng0_w[e0_w_ptr:e0_w_ptr + nw]
            i_slice = eng0_i[e0_w_ptr:e0_w_ptr + nw]
            b_slice = eng0_b[e0_b_ptr:e0_b_ptr + nb]
            m_slice = stem_mult[:nm]
            x_slice = []
            e0_w_ptr += nw
            e0_b_ptr += nb

        elif rid == 57:  # Sparse FC and GAP multiplier.
            w_slice = fc_w[:nw]
            i_slice = fc_i[:nw]
            b_slice = fc_b[:nb]
            m_slice = []
            x_slice = [gap_mult]

        elif name.endswith(".projection"):
            proj_idx = 0 if name.startswith("layer2.0") else 1
            w_slice = eng2_w[e2_w_ptr:e2_w_ptr + nw]
            i_slice = eng2_i[e2_w_ptr:e2_w_ptr + nw]
            b_slice = eng2_b[e2_b_ptr:e2_b_ptr + nb]
            m_slice = proj_sc_mult[proj_idx * 64:proj_idx * 64 + nm]
            x_slice = [proj_in_mult[proj_idx]]
            e2_w_ptr += nw
            e2_b_ptr += nb

        elif name.endswith(".conv1"):
            # Map layerX.Y to block index 0..26.
            parts = name.split(".")
            stage = int(parts[0].replace("layer", "")) - 1
            block_idx = stage * 9 + int(parts[1])

            w_slice = eng0_w[e0_w_ptr:e0_w_ptr + nw]
            i_slice = eng0_i[e0_w_ptr:e0_w_ptr + nw]
            b_slice = eng0_b[e0_b_ptr:e0_b_ptr + nb]
            m_slice = conv1_mult[block_idx * 64:block_idx * 64 + nm]
            x_slice = [
                in_req_en[block_idx] & 1,
                in_req_mult[block_idx],
            ]
            e0_w_ptr += nw
            e0_b_ptr += nb

        elif name.endswith(".conv2"):
            parts = name.split(".")
            stage = int(parts[0].replace("layer", "")) - 1
            block_idx = stage * 9 + int(parts[1])

            w_slice = eng1_w[e1_w_ptr:e1_w_ptr + nw]
            i_slice = eng1_i[e1_w_ptr:e1_w_ptr + nw]
            b_slice = eng1_b[e1_b_ptr:e1_b_ptr + nb]
            m_slice = main_mult[block_idx * 64:block_idx * 64 + nm]
            x_slice = [id_sc_mult[block_idx]]
            e1_w_ptr += nw
            e1_b_ptr += nb

        else:
            raise ValueError(f"Unknown record name: {name}")

        # Verify every field before packing; zip() alone would silently
        # truncate mismatched weight/index arrays.
        _check_slice(f"{name} weights", w_slice, nw)
        _check_slice(f"{name} indices", i_slice, nw)
        _check_slice(f"{name} biases", b_slice, nb)
        _check_slice(f"{name} multipliers", m_slice, nm)
        _check_slice(f"{name} extras", x_slice, ne)

        # Pack each weight/index pair into one 16-bit word:
        # {5'd0, index[2:0], weight[7:0]}.
        for weight, index in zip(w_slice, i_slice):
            packed_word = ((index & 0x7) << 8) | (weight & 0xFF)
            words_u16.append(packed_word)

        # Pack 32-bit fields as low 16-bit word followed by high 16-bit word.
        for value in b_slice + m_slice + x_slice:
            value_u32 = value & 0xFFFFFFFF
            words_u16.append(value_u32 & 0xFFFF)
            words_u16.append((value_u32 >> 16) & 0xFFFF)

        actual_record_words = len(words_u16) - base
        if actual_record_words != count:
            raise ValueError(
                f"Word count mismatch in {name}: expected {count}, "
                f"packed {actual_record_words}"
            )

    if len(words_u16) != TOTAL_PARAM_WORDS:
        raise ValueError(
            f"Total parameter size mismatch: expected {TOTAL_PARAM_WORDS} "
            f"words, packed {len(words_u16)}"
        )

    return struct.pack(f"<{len(words_u16)}H", *words_u16)


def pack_images(data_dir: str, num_images: int = 5) -> bytes:
    """Pack num_images CIFAR-10 images as consecutive INT8 bytes."""
    if not 1 <= num_images <= 5:
        raise ValueError("--num-images must be between 1 and 5")

    raw = read_mem_hex(os.path.join(data_dir, "input_images.mem"))
    total_bytes = num_images * 3072

    if len(raw) < total_bytes:
        raise ValueError(
            f"Expected at least {total_bytes} image bytes, got {len(raw)}"
        )

    return np.array([value & 0xFF for value in raw[:total_bytes]], dtype=np.uint8).reshape(num_images, 3, 32, 32).transpose(0, 2, 3, 1).tobytes()


# ============================================================================
# 4. FPGA UART + UDP Host Driver
# ============================================================================
class Nexys4FSSHost:
    def __init__(
        self,
        uart_port: str,
        baud: int,
        fpga_ip: str,
        udp_port: int,
    ) -> None:
        self.ser = serial.Serial(
            uart_port,
            baudrate=baud,
            bytesize=serial.EIGHTBITS,
            parity=serial.PARITY_ODD,
            stopbits=serial.STOPBITS_ONE,
            timeout=15.0,
        )
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.fpga_addr = (fpga_ip, udp_port)

    def close(self) -> None:
        if getattr(self, "ser", None) is not None and self.ser.is_open:
            self.ser.close()
        if getattr(self, "sock", None) is not None:
            self.sock.close()

    def _expect_ack(self, context: str) -> None:
        response = self.ser.read(1)
        if len(response) != 1 or response[0] != ACK:
            received = response.hex() if response else "TIMEOUT"
            raise RuntimeError(
                f"[{context}] Expected ACK (0x06), got {received}"
            )

    def ping(self) -> None:
        self.ser.reset_input_buffer()
        self.ser.write(bytes([OP_PING]))
        response = self.ser.read(1)

        if len(response) != 1 or response[0] != PING_REPLY:
            received = response.hex() if response else "TIMEOUT"
            raise RuntimeError(f"PING failed: got {received}")

        print("[OK] Board PING -> 0xAA")

    def reset_flags(self) -> None:
        self.ser.write(bytes([OP_RESET]))
        self._expect_ack("OP_RESET")

    def get_status(self) -> dict:
        self.ser.write(bytes([OP_STATUS]))
        response = self.ser.read(1)

        if len(response) != 1:
            raise RuntimeError("OP_STATUS timeout")

        status = response[0]
        return {
            "raw": status,
            "fsm_busy": bool(status & 0x01),
            "net_busy": bool(status & 0x02),
            "ddr_calib": bool(status & 0x04),
            "eth_err": bool(status & 0x08),
            "sticky_err": bool(status & 0x10),
            "master_fault": bool(status & 0x20),
        }

    def stream_to_ddr(
        self,
        base_word: int,
        payload: bytes,
        pkt_delay_s: float = 0.02,
    ) -> None:
        if len(payload) % 2:
            raise ValueError("DDR payload must be 16-bit word aligned")

        word_count = len(payload) // 2

        # Send OP_LOAD_DDR + base_word (4-byte BE) + word_count (4-byte BE).
        command = struct.pack(">BII", OP_LOAD_DDR, base_word, word_count)
        for byte in command:
            self.ser.write(bytes([byte]))
            self.ser.flush()
            time.sleep(0.005)
        self._expect_ack("OP_LOAD_DDR")

        # UDP packet header: sequence[15:0] (BE), byte_len[15:0] (BE).
        time.sleep(0.01)  # Allow UART ACK transmission to finish.
        sequence = 0
        offset = 0

        while offset < len(payload):
            chunk = payload[offset:offset + UDP_MAX_BYTES]
            header = struct.pack(">HH", sequence & 0xFFFF, len(chunk))
            self.sock.sendto(header + chunk, self.fpga_addr)

            offset += len(chunk)
            sequence += 1

            if pkt_delay_s > 0:
                time.sleep(pkt_delay_s)

        # Allow the final DDR2 write burst to settle, then inspect status.
        time.sleep(max(0.05, pkt_delay_s))
        status = self.get_status()

        if (
            status["fsm_busy"]
            or status["eth_err"]
            or status["sticky_err"]
            or status["master_fault"]
        ):
            raise RuntimeError(
                f"DDR stream error after {sequence} packets: status={status}"
            )

        print(
            f"[OK] Streamed {word_count:,} words ({len(payload):,} B) "
            f"in {sequence} UDP packets -> DDR 0x{base_word:08X}"
        )

    def set_image(self, image_index: int) -> None:
        self.ser.write(bytes([OP_SET_IMG, image_index & 0xFF]))
        self._expect_ack(f"OP_SET_IMG({image_index})")

    def run_inference(self) -> float:
        start_time = time.perf_counter()
        self.ser.write(bytes([OP_RUN]))
        self._expect_ack("OP_RUN")
        return time.perf_counter() - start_time

    def read_result(self) -> tuple[list[int], int, int]:
        self.ser.write(bytes([OP_RESULT]))
        raw = self.ser.read(49)

        if len(raw) != 49:
            raise RuntimeError(
                f"OP_RESULT expected 49 bytes, received {len(raw)}"
            )

        logits = list(struct.unpack(">10i", raw[:40]))
        cycles = struct.unpack(">Q", raw[40:48])[0]
        predicted_class = raw[48] & 0x0F

        return logits, cycles, predicted_class


# ============================================================================
# 5. Main Verification & Regression Entry Point
# ============================================================================
def main() -> None:
    parser = argparse.ArgumentParser(
        description="Nexys 4 DDR ResNet-56 FSS Hardware Test"
    )
    parser.add_argument(
        "--uart",
        required=True,
        help="Serial port (e.g., COM4 or /dev/ttyUSB1)",
    )
    parser.add_argument("--baud", type=int, default=115200, help="UART baud rate")
    parser.add_argument(
        "--ip",
        default="192.168.1.50",
        help="FPGA static IP address (with static ARP)",
    )
    parser.add_argument("--port", type=int, default=5005, help="FPGA UDP port")
    parser.add_argument(
        "--data-dir",
        default="memory/resnet56_all5/full_system",
        help="Directory containing the golden .mem files",
    )
    parser.add_argument(
        "--num-images",
        type=int,
        default=5,
        help="Number of CIFAR-10 images to verify (1..5)",
    )
    args = parser.parse_args()

    if not 1 <= args.num_images <= 5:
        parser.error("--num-images must be between 1 and 5")

    print("=================================================================")
    print(" Packing ResNet-56 FSS Records & Quantized Input Images")
    print("=================================================================")

    param_blob = pack_ddr_records(args.data_dir)
    img_blob = pack_images(args.data_dir, args.num_images)

    expected_logits = read_mem_hex(
        os.path.join(args.data_dir, "expected_logits.mem"),
        signed_bits=32,
    )
    expected_count = args.num_images * 10
    if len(expected_logits) < expected_count:
        raise ValueError(
            f"expected_logits.mem contains {len(expected_logits)} values; "
            f"need at least {expected_count}"
        )

    host = Nexys4FSSHost(args.uart, args.baud, args.ip, args.port)

    try:
        host.ping()
        host.reset_flags()

        status = host.get_status()
        print(
            f"[INFO] Initial Status: DDR2 Calibrated={status['ddr_calib']}, "
            f"Raw=0x{status['raw']:02X}"
        )

        if not status["ddr_calib"]:
            raise RuntimeError(
                "DDR2 MIG calibration is NOT complete! "
                "Check the board clock and reset."
            )

        print("\n-----------------------------------------------------------------")
        print(" Uploading Parameters & Images to On-Board DDR2 via Ethernet")
        print("-----------------------------------------------------------------")
        host.stream_to_ddr(DDR_PARAM_BASE, param_blob)
        host.stream_to_ddr(DDR_IMG_BASE, img_blob)

        print("\n-----------------------------------------------------------------")
        print(
            f" Running Hardware Inference Regression "
            f"({args.num_images} Images)"
        )
        print("-----------------------------------------------------------------")

        total_mismatches = 0
        class_matches = 0
        cycle_list = []

        for image_index in range(args.num_images):
            host.set_image(image_index)
            wall_time_s = host.run_inference()
            hw_logits, hw_cycles, hw_class = host.read_result()

            ref_logits = expected_logits[
                image_index * 10:(image_index + 1) * 10
            ]
            ref_class = int(np.argmax(ref_logits))

            mismatches = sum(
                1
                for hw_value, ref_value in zip(hw_logits, ref_logits)
                if hw_value != ref_value
            )
            total_mismatches += mismatches

            if hw_class == ref_class:
                class_matches += 1

            cycle_list.append(hw_cycles)
            hw_time_s = hw_cycles / CLK_FREQ_HZ
            result_status = (
                "PASS"
                if mismatches == 0 and hw_class == ref_class
                else "FAIL"
            )

            print(f"\n[Image {image_index}] Status: {result_status}")
            print(
                f"  Cycles      : {hw_cycles:,} "
                f"({hw_time_s:.4f} s @ 50 MHz | "
                f"Wall: {wall_time_s:.4f} s)"
            )
            print(
                f"  Prediction  : HW={hw_class} "
                f"({CIFAR10_CLASSES[hw_class]}) | "
                f"REF={ref_class} ({CIFAR10_CLASSES[ref_class]})"
            )
            print(f"  Logits (HW) : {hw_logits}")
            print(f"  Logits (REF): {ref_logits}")
            print(f"  Mismatches  : {mismatches} / 10")

        print("\n=================================================================")
        print(" FINAL HARDWARE REGRESSION SUMMARY")
        print("=================================================================")
        print(
            f"  Images Verified     : {args.num_images} / {args.num_images}"
        )
        print(
            f"  Total Logit Checks  : "
            f"{args.num_images * 10 - total_mismatches} / "
            f"{args.num_images * 10} bit-exact"
        )
        print(
            f"  Top-1 Class Match   : {class_matches} / {args.num_images} "
            f"({100.0 * class_matches / args.num_images:.1f}%)"
        )
        print(
            f"  Mean HW Latency     : {np.mean(cycle_list):,.0f} cycles "
            f"({np.mean(cycle_list) / CLK_FREQ_HZ:.4f} s / image)"
        )
        print("=================================================================")

    finally:
        host.close()


if __name__ == "__main__":
    main()
