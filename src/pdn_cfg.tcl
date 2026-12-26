# Power grid for the protocol emulator, with three IHP SRAM macros (RM_IHPSG13_1P_4096x16): the program memory and the
# two halves of the shared data memory, side by side at the same height.
#
# On CMOS5L the tile's power grid is vertical Metal4 stripes (TopMetal1 above them is the Tiny Tapeout top level's),
# and the SRAM's power pins are vertical Metal4 bars on an 11.24 um grid (VDDARRAY!, VDD!, VSS!), with Metal4
# obstructions between them. A regular stripe pattern cannot land on all of them (the two halves of the array are
# 0.67 um apart on that grid, the middle is irregular, and VDD! / VDDARRAY! share columns with a gap between them).
# So, after pdngen has made the ordinary grid (stdcell stripes and rails, as LibreLane's default pdn_cfg.tcl does,
# without its per-macro grid), sram_power below:
#   1. removes the grid's Metal4 shapes (and their vias and pins) over each macro and over the channel above it; the
#      stripe pieces below a macro stay, as wires without pins (power pins must reach the tile's top edge);
#   2. lays two horizontal Metal3 straps in that channel (VPWR, then VGND), across both macros and reaching 160 um
#      beyond them on either side (or to the core edge), with Via3 arrays to every grid stripe of the same net they
#      cross;
#   3. extends every power bar that reaches a macro's top edge up across both straps (Metal4), with Via3 arrays
#      where bar and strap are the same net (VDD! and VDDARRAY! -> VPWR, VSS! -> VGND).
# The macros are placed in orientation N (src/config.json), with their tops at the same height, so their bars run
# vertically and their top ends face the channel; their signal pins are on their bottom edges.
#
# Based on LibreLane's scripts/openroad/common/pdn_cfg.tcl (Apache 2.0, Copyright 2025 LibreLane Contributors,
# adapted from OpenLane, Copyright 2020-2022 Efabless Corporation).

source $::env(SCRIPTS_DIR)/openroad/common/io.tcl
source $::env(SCRIPTS_DIR)/openroad/common/set_global_connections.tcl
set_global_connections

set secondary []
foreach vdd $::env(VDD_NETS) gnd $::env(GND_NETS) {
    if { $vdd != $::env(VDD_NET)} {
        lappend secondary $vdd
        set db_net [[ord::get_db_block] findNet $vdd]
        if {$db_net == "NULL"} {
            set net [odb::dbNet_create [ord::get_db_block] $vdd]
            $net setSpecial
            $net setSigType "POWER"
        }
    }
    if { $gnd != $::env(GND_NET)} {
        lappend secondary $gnd
        set db_net [[ord::get_db_block] findNet $gnd]
        if {$db_net == "NULL"} {
            set net [odb::dbNet_create [ord::get_db_block] $gnd]
            $net setSpecial
            $net setSigType "GROUND"
        }
    }
}

set_voltage_domain -name CORE -power $::env(VDD_NET) -ground $::env(GND_NET) \
    -secondary_power $secondary

set arg_list [list]
if { $::env(PDN_ENABLE_PINS) } {
    lappend arg_list -pins "$::env(PDN_VERTICAL_LAYER)"
}
define_pdn_grid \
    -name stdcell_grid \
    -starts_with POWER \
    -voltage_domain CORE \
    {*}$arg_list

set arg_list [list]
append_if_equals arg_list PDN_EXTEND_TO "core_ring" -extend_to_core_ring
append_if_equals arg_list PDN_EXTEND_TO "boundary" -extend_to_boundary
add_pdn_stripe \
    -grid stdcell_grid \
    -layer $::env(PDN_VERTICAL_LAYER) \
    -width $::env(PDN_VWIDTH) \
    -pitch $::env(PDN_VPITCH) \
    -offset $::env(PDN_VOFFSET) \
    -spacing $::env(PDN_VSPACING) \
    -starts_with POWER \
    {*}$arg_list

if { $::env(PDN_ENABLE_RAILS) == 1 } {
    add_pdn_stripe \
        -grid stdcell_grid \
        -layer $::env(PDN_RAIL_LAYER) \
        -width $::env(PDN_RAIL_WIDTH) \
        -followpins
    add_pdn_connect \
        -grid stdcell_grid \
        -layers "$::env(PDN_RAIL_LAYER) $::env(PDN_VERTICAL_LAYER)"
}

# ------------------------------------------------------------------------------------------------ the SRAM's power

namespace eval sram_power {
    variable inst_names {u_pmem.u_sram u_xmem.u_sram u_xmem.u_sram_hi}
    variable dbu 1000

    proc um {v} { variable dbu; return [expr {int(round($v * $dbu))}] }
    proc overlaps {ax1 ay1 ax2 ay2 bx1 by1 bx2 by2} {
        return [expr {$ax1 < $bx2 && $bx1 < $ax2 && $ay1 < $by2 && $by1 < $ay2}]
    }

    # an array of Via3 cuts filling the rectangle (all coordinates in DBU)
    proc via_array {swire via wtype x1 y1 x2 y2} {
        set step [um 0.48]
        set inset [um 0.30]
        set n 0
        for {set x [expr {$x1 + $inset}]} {$x <= $x2 - $inset} {incr x $step} {
            for {set y [expr {$y1 + $inset}]} {$y <= $y2 - $inset} {incr y $step} {
                odb::dbSBox_create $swire $via $x $y $wtype
                incr n
            }
        }
        return $n
    }

    # index of the first region (a list of {x1 y1 x2 y2}) that the box overlaps, or -1
    proc region_of {regions x1 y1 x2 y2} {
        set i 0
        foreach r $regions {
            if { [overlaps $x1 $y1 $x2 $y2 {*}$r] } { return $i }
            incr i
        }
        return -1
    }

    proc run {} {
        variable inst_names
        variable dbu
        set block [ord::get_db_block]
        set tech [ord::get_db_tech]
        set dbu [$block getDbUnitsPerMicron]
        set m3 [$tech findLayer Metal3]
        set m4 [$tech findLayer Metal4]
        set via [$tech findVia Via3_XX]
        set core [$block getCoreArea]
        set cx1 [$core xMin]; set cy1 [$core yMin]; set cx2 [$core xMax]; set cy2 [$core yMax]

        # the regions the ordinary grid leaves to us: over each macro and the channel above it
        set insts {}
        set regions {}
        set my2 ""
        set all_x1 $cx2; set all_x2 $cx1
        foreach name $inst_names {
            set inst [$block findInst $name]
            if { $inst == "NULL" } { puts "\[ERROR\] sram_power: no instance $name"; exit 1 }
            if { [$inst getOrient] != "R0" } { puts "\[ERROR\] sram_power: $name must be in orientation N"; exit 1 }
            set bb [$inst getBBox]
            puts "sram_power: $name at ([$bb xMin] [$bb yMin])-([$bb xMax] [$bb yMax]), core ($cx1 $cy1)-($cx2 $cy2), dbu $dbu"
            if { $my2 != "" && [$bb yMax] != $my2 } { puts "\[ERROR\] sram_power: the macros' tops must line up"; exit 1 }
            set my2 [$bb yMax]
            lappend insts $inst
            lappend regions [list [expr {[$bb xMin] - [um 0.6]}] [expr {[$bb yMin] - [um 0.6]}] \
                                  [expr {[$bb xMax] + [um 0.6]}] [expr {$cy2 + [um 2]}]]
            set all_x1 [expr {min($all_x1, [$bb xMin])}]
            set all_x2 [expr {max($all_x2, [$bb xMax])}]
        }

        # rails: the row boundaries above the macro (rails are centred on them)
        set row_h [um 3.78]
        set k [expr {int(ceil(double($my2 - $cy1) / $row_h))}]
        set rail1 [expr {$cy1 + $k * $row_h}]
        # VPWR strap between rail1 and rail1+row, VGND strap two rows higher
        set s_in [um 0.47]
        set vp_y1 [expr {$rail1 + $s_in}];               set vp_y2 [expr {$rail1 + $row_h - $s_in}]
        set vg_y1 [expr {$rail1 + 2 * $row_h + $s_in}];  set vg_y2 [expr {$rail1 + 3 * $row_h - $s_in}]
        if { $vg_y2 > $cy2 } { puts "\[ERROR\] sram_power: no room above the macro for the straps"; exit 1 }
        set ext_top [expr {$vg_y2 + [um 0.6]}]
        puts "sram_power: rail at $rail1, VPWR strap $vp_y1..$vp_y2, VGND strap $vg_y1..$vg_y2"

        set strap_x1 [expr {max($cx1, $all_x1 - [um 160])}]
        set strap_x2 [expr {min($cx2, $all_x2 + [um 160])}]

        array set straps {}
        set removed 0; set kept 0; set vias 0
        foreach netname {VPWR VGND} {
            set net [$block findNet $netname]
            set wtype ""
            set stripes {}
            foreach sw [$net getSWires] {
                foreach box [$sw getWires] {
                    if { $wtype == "" && ![$box isVia] } { set wtype [$box getWireShapeType] }
                    set x1 [$box xMin]; set y1 [$box yMin]; set x2 [$box xMax]; set y2 [$box yMax]
                    set r [region_of $regions $x1 $y1 $x2 $y2]
                    if { $r < 0 } {
                        if { ![$box isVia] && [$box getTechLayer] == $m4 } {
                            lappend stripes [list $x1 $y1 $x2 $y2]
                        }
                        continue
                    }
                    set ry1 [lindex $regions $r 1]
                    if { ![$box isVia] && [$box getTechLayer] == $m4 && $y1 < $ry1 } {
                        odb::dbSBox_create $sw $m4 $x1 $y1 $x2 $ry1 [$box getWireShapeType]
                        incr kept
                    }
                    odb::dbSBox_destroy $box
                    incr removed
                }
            }
            # power pins (bterm shapes) on the removed parts
            set bterm [$block findBTerm $netname]
            if { $bterm != "NULL" } {
                foreach bpin [$bterm getBPins] {
                    set boxes {}
                    set touched 0
                    foreach b [$bpin getBoxes] {
                        set x1 [$b xMin]; set y1 [$b yMin]; set x2 [$b xMax]; set y2 [$b yMax]
                        if { [region_of $regions $x1 $y1 $x2 $y2] >= 0 } {
                            # no pin on the piece left below the macro: Tiny Tapeout's power pins must reach the
                            # tile's top edge (the piece stays as wire, powered through the rails)
                            set touched 1
                        } else {
                            lappend boxes [list [$b getTechLayer] $x1 $y1 $x2 $y2]
                        }
                    }
                    if { $touched } {
                        set status [$bpin getPlacementStatus]
                        odb::dbBPin_destroy $bpin
                        if { [llength $boxes] } {
                            set nb [odb::dbBPin_create $bterm]
                            foreach b $boxes { odb::dbBox_create $nb {*}$b }
                            $nb setPlacementStatus $status
                        }
                    }
                }
            }
            # the strap, and a via array to every stripe of this net it crosses
            if { $netname == "VPWR" } { set sy1 $vp_y1; set sy2 $vp_y2 } else { set sy1 $vg_y1; set sy2 $vg_y2 }
            set sw [odb::dbSWire_create $net "ROUTED"]
            odb::dbSBox_create $sw $m3 $strap_x1 $sy1 $strap_x2 $sy2 $wtype
            set crossed 0
            foreach s $stripes {
                lassign $s x1 y1 x2 y2
                if { $x1 >= $strap_x1 && $x2 <= $strap_x2 && $y1 <= $sy1 && $y2 >= $sy2 } {
                    incr vias [via_array $sw $via $wtype $x1 $sy1 $x2 $sy2]
                    incr crossed
                }
            }
            puts "sram_power: $netname strap crosses $crossed grid stripes"
            if { $crossed == 0 } { puts "\[ERROR\] sram_power: the $netname strap reaches no stripe"; exit 1 }
            set straps($netname) [list $sw $sy1 $sy2 $wtype]
        }
        puts "sram_power: removed $removed grid shapes over the macros (kept $kept pieces below them)"

        # each macro's power bars that reach its top edge: extend them across both straps
        foreach inst $insts {
            set master [$inst getMaster]
            set mh [$master getHeight]
            set mx1 [[$inst getBBox] xMin]
            set bars 0
            foreach {pin netname} {VDD! VPWR VDDARRAY! VPWR VSS! VGND} {
                set mterm [$master findMTerm $pin]
                lassign $straps($netname) sw sy1 sy2 wtype
                foreach mpin [$mterm getMPins] {
                    foreach g [$mpin getGeometry] {
                        if { [$g getTechLayer] != $m4 || [$g yMax] < $mh } { continue }
                        set x1 [expr {$mx1 + [$g xMin]}]; set x2 [expr {$mx1 + [$g xMax]}]
                        odb::dbSBox_create $sw $m4 $x1 [expr {$my2 - [um 1]}] $x2 $ext_top $wtype
                        incr vias [via_array $sw $via $wtype $x1 $sy1 $x2 $sy2]
                        incr bars
                    }
                }
            }
            puts "sram_power: extended $bars power bars of [$inst getName]"
            if { $bars < 40 } { puts "\[ERROR\] sram_power: only $bars bars reach the top edge"; exit 1 }
        }
        puts "sram_power: $vias Via3 cuts in all"
    }
}

# run after pdngen (scripts/openroad/pdn.tcl calls pdngen once, then writes the result)
rename pdngen sram_power::pdngen_orig
proc pdngen {args} {
    sram_power::pdngen_orig {*}$args
    sram_power::run
}
