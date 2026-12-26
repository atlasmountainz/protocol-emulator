#!/bin/bash
# Run the formal proofs with Yosys. Two engines:
#   ENGINE=abc (default): Yosys turns each harness into an AIGER model and its bundled ABC (yosys-abc) checks the
#     base case with bounded model checking (bmc3) and the induction step with k-induction (ind), both DEPTH
#     frames deep. This is what fits in memory for the full design (a few minutes and a few hundred MB per proof).
#   ENGINE=smtbmc: yosys-smtbmc with an SMT solver (SOLVER=z3 by default), the same base case and induction step.
#     It needs much more memory on the current design (z3 ran out of 7 GB on the pipeline proof's base case).
#   formal/run.sh            # pipeline invariants + thread isolation for threads 0..3
#   formal/run.sh mutant     # prove the proof can fail: run the proofs against deliberately broken CPUs
# Needs: yosys (with yosys-abc); for ENGINE=smtbmc also yosys-smtbmc and the solver.
set -e
cd "$(dirname "$0")/.."
OUT=${FORMAL_OUT:-/tmp/formal_out}
mkdir -p "$OUT"
CPU=${CPU:-src/cpu.v}
DEPTH=${DEPTH:-12}
ENGINE=${ENGINE:-abc}
SOLVER=${SOLVER:-z3}         # for ENGINE=smtbmc: any solver yosys-smtbmc knows: z3, yices, ...

prove() {   # prove <name> <top module> <extra yosys read args...>   (BASE_ONLY=1: counterexample search only)
  name=$1; top=$2; shift 2
  if [ "$ENGINE" = abc ]; then
    yosys -q -p "read_verilog -formal -DFORMAL $CPU $* ; prep -top $top ; flatten ; memory_map ; opt -fast ; \
                 async2sync ; chformal -assume -early ; chformal -live -fair -cover -remove ; opt_clean ; \
                 setundef -anyseq ; opt -keepdc -fast ; setundef -undriven -anyseq ; setattr -unset keep ; \
                 delete -output ; opt -full ; techmap ; opt -fast ; dffunmap ; abc -g AND -fast ; opt_clean ; \
                 write_aiger -I -B -zinit $OUT/$name.aig" 2>&1 | grep -v -i warning || true
    echo "== $name: base case (from reset / assumed start) + induction, depth $DEPTH"
    # the assumptions become AIGER constraints; fold them into the properties, then one output for all of them
    r=$(yosys-abc -c "read_aiger $OUT/$name.aig; fold; strash; orpos; bmc3 -F $DEPTH" 2>&1 | grep -E "asserted" || true)
    echo "   base case: $r"
    case "$r" in
      *"was asserted"*) echo "Status: FAILED (counterexample)" ;;
      *"No output asserted"*) echo "Status: PASSED" ;;
      *) echo "Status: UNKNOWN" ;;
    esac
    [ -n "$BASE_ONLY" ] && return 0
    r=$(yosys-abc -c "read_aiger $OUT/$name.aig; fold; strash; orpos; ind -F $DEPTH" 2>&1 | grep -E "equivalent|NOT|undecided|inconclusive|failed" || true)
    echo "   induction: $r"
    case "$r" in
      *"Networks are equivalent"*) echo "Status: PASSED" ;;
      *) echo "Status: FAILED (not proved by induction)" ;;
    esac
    return 0
  fi
  yosys -q -p "read_verilog -formal -DFORMAL $CPU $* ; \
               prep -top $top ; flatten ; memory_map -rom-only ; async2sync ; dffunmap ; \
               write_smt2 -wires $OUT/$name.smt2" 2>&1 | grep -v -i warning || true
  echo "== $name: base case (from reset / assumed start) + induction, depth $DEPTH"
  yosys-smtbmc -s $SOLVER -t $DEPTH --dump-vcd "$OUT/$name.vcd" "$OUT/$name.smt2" | grep -E "Status|Reached|Assert|failed|passed" | tail -3
  [ -n "$BASE_ONLY" ] && return 0
  yosys-smtbmc -s $SOLVER -i -t $DEPTH --dump-vcd "$OUT/$name.ind.vcd" "$OUT/$name.smt2" | grep -E "Status|Reached|Assert|failed|passed|PASSED|FAILED" | tail -3
}

MODE=${1:-all}

iso() {  # iso <T> <name-prefix>
  sed "s/parameter T = 0 /parameter T = $1 /" formal/isolation.v > "$OUT/iso_t$1.v"
  prove $2$1 isolation "$OUT/iso_t$1.v"
}

case "$MODE" in
  pipeline) prove pipeline pipeline formal/pipeline.v ;;
  iso)      for T in 0 1 2 3; do iso $T iso_t; done ;;
  iso[0-3]) iso ${MODE#iso} iso_t ;;      # one thread only (so the four can run in parallel)
  mutant)   # Deliberately broken CPUs. Every one of these runs must report FAILED, otherwise the proofs are vacuous.
            #  M1: a thread's shift result depends on the NEXT thread's program counter  (isolation, 4 threads)
            #  M2: a data-memory load reads the NEXT thread's memory                      (isolation, 4 threads)
            #  M3: the PC forwarding path for a thread owning two slots is removed        (pipeline invariants)
            #  M4: a thread's shared-memory pointer is read from the NEXT thread's          (isolation, 4 threads)
            mut() {  # mut <name> <sed expression>
              sed "$2" src/cpu.v > "$OUT/cpu_$1.v"
              cmp -s src/cpu.v "$OUT/cpu_$1.v" && { echo "mutation $1 did not apply"; exit 1; }
              return 0
            }
            mut m1 "s/a_n = {1'b0, a_e\\[7:1\\]};/a_n = {1'b0, a_e[7:1]} ^ {7'b0, pc_q[8*(e ^ 2'd1)]};/"
            mut m2 "s/wire \\[7:0\\]  m_rd   = dmem_q\\[8\\*{e, m_idx} +: 8\\];/wire [7:0]  m_rd   = dmem_q[8*{e ^ 2'd1, m_idx} +: 8];/"
            mut m3 "s/(e_valid \\&\\& e == ftn)     ? pc_e_new :/(e_valid \\&\\& e == ftn)     ? {pg_e, pc_e} :/"
            mut m4 "s/wire \\[13:0\\] dp_e   = dp_q\\[14\\*e +: 14\\];/wire [13:0] dp_e   = dp_q[14*(e ^ 2'd1) +: 14];/"
            BASE_ONLY=1
            CPU="$OUT/cpu_m1.v"; for T in 0 1 2 3; do iso $T mut1_t; done
            CPU="$OUT/cpu_m2.v"; for T in 0 1 2 3; do iso $T mut2_t; done
            CPU="$OUT/cpu_m4.v"; for T in 0 1 2 3; do iso $T mut4_t; done
            CPU="$OUT/cpu_m3.v"; prove mut3_pipeline pipeline formal/pipeline.v ;;
  all)      prove pipeline pipeline formal/pipeline.v
            for T in 0 1 2 3; do iso $T iso_t; done ;;
esac
