"""Run CIFAR-10 accuracy on the existing ResNet-56 FPGA bitstream.
Uses the verified odd-parity host driver; no changes to FPGA RTL.
"""
import argparse
import contextlib
import csv
import hashlib
import json
import sys
import time
import traceback
from pathlib import Path

import numpy as np


def pack_images(images):
    # Existing board driver converts CHW to HWC; preserve signed INT8 bits.
    if images.dtype != np.int8 or images.ndim != 4 or images.shape[1:] != (3, 32, 32):
        raise ValueError("Expected NCHW INT8 images")
    return np.ascontiguousarray(images.transpose(0, 2, 3, 1)).tobytes()


def safe_stream(host, address, payload):
    for offset in range(0, len(payload), 7340):
        for attempt in range(5):
            try:
                host.stream_to_ddr(address + offset // 2, payload[offset:offset+7340],
                                   pkt_delay_s=0.05)
                break
            except RuntimeError:
                status = host.get_status()
                if (attempt == 4 or not status["eth_err"] or not status["ddr_calib"]
                    or any(status[k] for k in ("fsm_busy", "net_busy", "sticky_err", "master_fault"))):
                    raise
                print(f"Retrying DDR chunk at word 0x{address+offset//2:08X}")
                host.reset_flags()
                time.sleep(0.5)


def check_status(host):
    # In this board RTL pkt_other/pkt_bad can latch eth_err even while no
    # upload is in progress. Upload status is independently checked by
    # stream_to_ddr and safe_stream, so only clear it here, when idle.
    s = host.get_status()
    if not s["ddr_calib"] or any(s[k] for k in ("fsm_busy", "net_busy", "sticky_err", "master_fault")):
        raise RuntimeError(f"Unexpected board status: {s}")
    if s["eth_err"]:
        print("[WARN] Ethernet flag while idle after inference; clearing (no active upload)", flush=True)
        host.reset_flags()


def run(args):
    import test_board_50MHz_odd_parity as driver
    data = np.load(args.npz, allow_pickle=False)
    images = data["images"]
    labels = data["labels"]
    fc_scale = float(data["fc_input_scale"])
    weight_scales = data["fc_weight_scales"].astype(np.float64)
    input_scale = float(data["input_scale"])
    if images.dtype != np.int8 or images.shape != (1000, 3, 32, 32):
        raise ValueError("Expected exactly 1000 NCHW INT8 input images")
    if labels.shape != (1000,) or not np.issubdtype(labels.dtype, np.integer) or np.any((labels < 0) | (labels > 9)):
        raise ValueError("Invalid CIFAR-10 labels")
    if weight_scales.shape != (10,) or not np.all(np.isfinite(weight_scales)) or not np.all(weight_scales > 0):
        raise ValueError("Invalid FC weight scales")
    if not np.isfinite(fc_scale) or fc_scale <= 0 or not np.isfinite(input_scale) or input_scale <= 0:
        raise ValueError("Invalid activation scales")
    reference = data["integer_logits"] if "integer_logits" in data.files else None
    notebook_pred = data["predictions"] if "predictions" in data.files else None
    if reference is not None and (reference.shape != (1000,10) or reference.dtype != np.int32):
        raise ValueError("Expected INT32 notebook logits with shape (1000,10)")
    if notebook_pred is not None and (notebook_pred.shape != (1000,) or not np.issubdtype(notebook_pred.dtype, np.integer) or np.any((notebook_pred < 0)|(notebook_pred > 9))):
        raise ValueError("Invalid notebook prediction array")
    # Use the notebook's float32 scaling order for prediction.
    factors = weight_scales.astype(np.float32)
    params = driver.pack_ddr_records(str(args.data_dir))
    provenance = {
        "architecture_label": args.architecture,
        "clock_mhz": args.clock_mhz,
        "parameter_sha256": hashlib.sha256(params).hexdigest(),
        "npz_sha256": hashlib.sha256(args.npz.read_bytes()).hexdigest(),
        "input_scale": input_scale,
        "fc_input_scale": fc_scale,
        "fc_weight_scales": weight_scales.tolist(),
        "requested_images": args.count,
        "start_index": args.start,
    }
    print(json.dumps(provenance, indent=2), flush=True)
    host = driver.Nexys4FSSHost(args.uart, args.baud, args.ip, args.port)
    cycles_list, wall_list = [], []
    raw_correct = scaled_correct = raw_agree = exact_count = prediction_agree = notebook_correct = 0
    matrix = np.zeros((10,10), dtype=np.int64)
    start_time = time.perf_counter()
    try:
        host.ping()
        host.reset_flags()
        check_status(host)
        safe_stream(host, driver.DDR_PARAM_BASE, params)
        # Validate the existing parameter image and board path using all five
        # original exact integer references before accepting any new results.
        expected = driver.read_mem_hex(str(args.data_dir / "expected_logits.mem"), signed_bits=32)
        if len(expected) < 50:
            raise ValueError("Missing original five-image references")
        gold_images = driver.pack_images(str(args.data_dir), 5)
        if reference is not None and (pack_images(images[:5]) != gold_images or not np.array_equal(reference[:5].reshape(-1), expected[:50])):
            raise RuntimeError("Notebook export first five images or integer logits differ from original reference; check model identity")
        safe_stream(host, driver.DDR_IMG_BASE, gold_images)
        for i in range(5):
            host.set_image(i)
            host.run_inference()
            logits, cycles, pred = host.read_result()
            check_status(host)
            if list(logits) != list(expected[i*10:(i+1)*10]) or pred != int(np.argmax(logits)):
                raise RuntimeError(f"Original five-image preflight failed at image {i}")
        print("PREFLIGHT PASS: 50/50 original integer logits", flush=True)
        with (args.output / "predictions.csv").open("x", newline="", encoding="utf-8") as handle:
            writer = csv.writer(handle)
            writer.writerow(["image_index","ground_truth","fpga_raw_class","scaled_class","raw_correct",
                             "scaled_correct","cycles","core_latency_s","wall_run_s","notebook_class","notebook_class_match","integer_logit_matches"] +
                            [f"logit_int_{i}" for i in range(10)] +
                            [f"logit_scaled_{i}" for i in range(10)] + [f"notebook_int_{i}" for i in range(10)])
            handle.flush()
            end = args.start + args.count
            for base in range(args.start, end, args.batch):
                stop = min(base + args.batch, end)
                print(f"Uploading images {base}..{stop-1}", flush=True)
                safe_stream(host, driver.DDR_IMG_BASE, pack_images(images[base:stop]))
                for index in range(base, stop):
                    # Board's OP_SET_IMG index is 8 bits; reuse batch slots.
                    host.set_image(index - base)
                    wall = host.run_inference()
                    logits, cycles, pred = host.read_result()
                    check_status(host)
                    if len(logits) != 10 or cycles <= 0 or pred not in range(10):
                        raise RuntimeError(f"Invalid inference result at image {index}")
                    raw_argmax = int(np.argmax(logits))
                    if pred != raw_argmax:
                        raise RuntimeError(f"FPGA raw class does not match raw logits on image {index}")
                    scaled = (np.asarray(logits, dtype=np.float32) * np.float32(fc_scale)) * factors
                    p = int(np.argmax(scaled))
                    gt = int(labels[index])
                    raw_correct += int(pred == gt)
                    scaled_correct += int(p == gt)
                    raw_agree += int(pred == p)
                    matrix[gt,p] += 1
                    matches = int(np.count_nonzero(np.asarray(logits, dtype=np.int64) == reference[index])) if reference is not None else None
                    nclass = int(notebook_pred[index]) if notebook_pred is not None else None
                    if matches is not None:
                        exact_count += matches
                    if nclass is not None:
                        prediction_agree += int(p == nclass)
                        notebook_correct += int(gt == nclass)
                    cycles_list.append(cycles)
                    wall_list.append(wall)
                    latency = cycles / (args.clock_mhz * 1e6)
                    writer.writerow([index,gt,pred,p,int(pred==gt),int(p==gt),cycles,latency,wall,nclass,
                                     int(p==nclass) if nclass is not None else None,matches] +
                                    list(logits) + scaled.tolist() +
                                    (reference[index].tolist() if reference is not None else [None]*10))
                    handle.flush()
                    n = len(cycles_list)
                    print(f"[{n}/{args.count}] image={index} truth={gt} raw={pred} scaled={p} "
                          f"cycles={cycles:,} accuracy={100*scaled_correct/n:.2f}%", flush=True)
        n = len(cycles_list)
        avg = float(np.mean(cycles_list))
        summary = dict(provenance, images_tested=n, original_preflight_logits_matched=50,
                       raw_accuracy_pct=100*raw_correct/n,
                       scaled_accuracy_pct=100*scaled_correct/n,
                       raw_scaled_class_agreement_pct=100*raw_agree/n,
                       mean_cycles=avg, min_cycles=min(cycles_list), max_cycles=max(cycles_list),
                       mean_core_latency_s=avg/(args.clock_mhz*1e6),
                       core_throughput_img_s=(args.clock_mhz*1e6)/avg,
                       mean_run_wall_s=float(np.mean(wall_list)),
                       total_test_wall_s=time.perf_counter()-start_time,
                       extended_bit_exact_check="Available" if reference is not None else "Unavailable: export contains no reference logits",
                       integer_logits_checked=n*10 if reference is not None else 0,
                       integer_logits_matched=exact_count if reference is not None else None,
                       notebook_prediction_agreement_pct=100*prediction_agree/n if notebook_pred is not None else None,
                       notebook_accuracy_pct=100*notebook_correct/n if notebook_pred is not None else None)
        np.savetxt(args.output / "confusion_matrix.csv", matrix, fmt="%d", delimiter=",",
                   header="true rows, scaled predicted columns; class order 0..9")
        (args.output / "summary.json").write_text(json.dumps(summary, indent=2)+"\n", encoding="utf-8")
        print("FINAL ACCURACY SUMMARY\n" + json.dumps(summary, indent=2), flush=True)
    finally:
        host.close()


class Tee:
    def __init__(self, *streams):
        self.streams = streams
    def write(self, text):
        for stream in self.streams:
            stream.write(text)
        return len(text)
    def flush(self):
        for stream in self.streams:
            stream.flush()


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--npz", type=Path, required=True)
    p.add_argument("--data-dir", type=Path, default=Path("memory/resnet56_all5/full_system"))
    p.add_argument("--uart", default="COM6")
    p.add_argument("--baud", type=int, default=115200)
    p.add_argument("--ip", default="192.168.1.50")
    p.add_argument("--port", type=int, default=5005)
    p.add_argument("--clock-mhz", type=float, default=50)
    p.add_argument("--architecture", required=True, help="Label of programmed bitstream")
    p.add_argument("--count", type=int, default=1000)
    p.add_argument("--start", type=int, default=0)
    p.add_argument("--batch", type=int, default=128)
    p.add_argument("--output", type=Path, required=True, help="New output directory; never overwrites a test")
    args = p.parse_args()
    if not (0 <= args.start < 1000 and 1 <= args.count <= 1000-args.start and 1 <= args.batch <= 256
            and np.isfinite(args.clock_mhz) and args.clock_mhz > 0):
        p.error("Invalid start/count/batch/clock")
    args.output.mkdir(parents=True, exist_ok=False)
    with (args.output / "hardware_regression.log").open("x", encoding="utf-8", buffering=1) as log:
        with contextlib.redirect_stdout(Tee(sys.stdout,log)), contextlib.redirect_stderr(Tee(sys.stderr,log)):
            try:
                run(args)
            except Exception:
                traceback.print_exc()
                return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
