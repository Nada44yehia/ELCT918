"""Generate non-destructive 16/32/64-PE candidate RTL from the verified project.
Run on Windows: py prepare_pe_scaling.py --root "C:\\Users\\samas\\Downloads\\ResNet56_Project\\FullSystem"
No Vivado files or original RTL are modified. The candidate files must be added
to a separate experimental Vivado project in place of the original two files.
"""
import argparse
from pathlib import Path
import re

def replace_once(source, old, new):
    count = source.count(old)
    if count != 1:
        raise ValueError(f"Expected exactly one occurrence ({count} found): {old!r}")
    return source.replace(old, new, 1)

def patch_engine(source):
    replacements = [
        ("localparam AW = 14;", """localparam AW = 14;
    // One bank per PE. Each bank stores the filters for its lane in successive groups.
    localparam integer PE_SHIFT = $clog2(NUM_PE);
    localparam integer BANK_DEPTH = (64 / NUM_PE) * 18 * 16;
    localparam integer BANK_AW = $clog2(BANK_DEPTH);
    localparam integer SUPPORTED_PE = (NUM_PE == 16 || NUM_PE == 32 || NUM_PE == 64);"""),
        ("reg  [3:0]  wr_pe;", "reg  [PE_SHIFT-1:0] wr_pe;"),
        ("reg  [1:0]  wr_grp;", "reg  [2:0]  wr_grp;"),
        ("wire [3:0] wr_bank_sel = wr_pe;", "wire [PE_SHIFT-1:0] wr_bank_sel = wr_pe;"),
        ("wr_entry        <= 4'd0;", "wr_entry        <= 4'd0;"),
        ("wr_pe           <= 4'd0;", "wr_pe           <= 0;"),
        ("wr_grp          <= 2'd0;", "wr_grp          <= 0;"),
        ("if (wr_pe == 4'd15)", "if (wr_pe == NUM_PE - 1)"),
        ("wr_pe  <= 4'd0;", "wr_pe  <= 0;"),
        ("wr_grp <= wr_grp + 2'd1;", "wr_grp <= wr_grp + 3'd1;"),
        ("wr_pe <= wr_pe + 4'd1;", "wr_pe <= wr_pe + 1'b1;"),
        ("wire [2:0]  base_grp     = base[6:4];", "wire [2:0]  base_grp     = base >> PE_SHIFT;"),
        ("(wr_bank_addr < 11'd1152)", "(wr_bank_addr < BANK_DEPTH)"),
        ("BRAM_top #(.DATA_W(11), .DEPTH(1152), .ADDR_W(11))", "BRAM_top #(.DATA_W(11), .DEPTH(BANK_DEPTH), .ADDR_W(BANK_AW))"),
        (".addr(bank_write ? wr_bank_addr : bank_rd_addr)", ".addr(bank_write ? wr_bank_addr[BANK_AW-1:0] : bank_rd_addr[BANK_AW-1:0])"),
        ("(NUM_PE != 16)", "(!SUPPORTED_PE)"),
        ("(NUM_PE == 16)) begin", "(SUPPORTED_PE)) begin"),
    ]
    for old,new in replacements:
        source = replace_once(source,old,new)
    # Do not change the CSB chunk size, vector size, accumulation, or output order.
    source = source.replace("16-bank parallel", "parameterized bank-parallel")
    source = source.replace("16 parallel weight banks", "NUM_PE parallel weight banks")
    source = source.replace("16 Parallel Weight Banks: 16 x 1152 x 11-bit", "NUM_PE parallel weight banks, each BANK_DEPTH x 11-bit")
    source = source.replace("Sequential 16-Bank", "Sequential Parameterized-Bank")
    source = source.replace("Parallel 16-Bank", "Parallel Parameterized-Bank")
    source = source.replace("base / 16", "base / NUM_PE")
    source = source.replace("Broadcast all 16 bank outputs into all 16 PEs simultaneously!", "Load one distinct weight-bank output into each active PE simultaneously.")
    source = source.replace("Parallel 16-bank weight load", "Parallel banked weight load")
    return source

def patch_top(source):
    source = replace_once(source, "module nexys4_ddr_fss_top #(\n", "module nexys4_ddr_fss_top #(\n    parameter integer NUM_PE = 16,\n")
    return replace_once(source, "fss_ddr_network #(.NUM_PE(16))", "fss_ddr_network #(.NUM_PE(NUM_PE))")

def check_mapping():
    # Exhaustive address equivalence for supported shapes and every weight entry.
    # This is an arithmetic check, not an RTL simulation.
    for pe in (16,32,64):
        depth = 64//pe*18*16
        for ic in (3,16,32,64):
            for k in (1,3):
                chunks = (ic*k*k+31)//32
                for oc in (16,32,64):
                    written = {}
                    wr_pe=wr_grp=wr_chunk=wr_entry=0
                    for addr in range(oc*chunks*16):
                        bank_addr=(wr_grp*chunks+wr_chunk)*16+wr_entry
                        assert 0<=bank_addr<depth
                        assert (wr_pe,bank_addr) not in written
                        written[wr_pe,bank_addr]=addr
                        wr_entry+=1
                        if wr_entry==16:
                            wr_entry=0
                            wr_chunk+=1
                            if wr_chunk==chunks:
                                wr_chunk=0
                                wr_pe+=1
                                if wr_pe==pe:
                                    wr_pe=0
                                    wr_grp+=1
                    for base in range(0,oc,pe):
                        for p in range(min(pe,oc-base)):
                            for c in range(chunks):
                                for e in range(16):
                                    a=((base//pe)*chunks+c)*16+e
                                    assert written[p,a]==((base+p)*chunks+c)*16+e

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path.cwd(),help="FullSystem directory")
    args=parser.parse_args()
    root=args.root.resolve()
    eng=root/"rtl"/"fss_compact_engine.v"
    top=root/"rtl"/"nexys4_ddr_fss_top.sv"
    out=root/"pe_scaling"
    try:
        engine=patch_engine(eng.read_text(encoding="utf-8-sig"))
        board=patch_top(top.read_text(encoding="utf-8-sig"))
        check_mapping()
        if out.exists():
            raise ValueError(f"{out} already exists; move or rename it before generating again.")
        out.mkdir()
        (out/eng.name).write_text(engine,encoding="utf-8")
        (out/top.name).write_text(board,encoding="utf-8")
    except (OSError,ValueError,AssertionError) as exc:
        parser.exit(1,f"STOP: {exc}\nOriginal source files were not modified.\n")
    print("PASS: exhaustive weight-bank mapping check for 16, 32, 64 PEs.")
    print("Created candidate files:",out)
    print("Original RTL and bitstream unchanged.")
    print("Next: use candidate files in separate Vivado experiment; simulate before synthesis.")
if __name__=="__main__":
    main()
