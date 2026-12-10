
/"num_cells":/ {
    cells = $2 + 0
}
/"num_memories":/ {
    memories = $2 + 0
}
/DFF.*":/ {
    registers[$1] = $2 + 0
}
/LATCH.*":/ {
    latches += $2 + 0
}
END {
    # The flattened report also contains a design-total block with the same
    # cell tally. Count cell types once when both blocks are emitted.
    for (kind in registers)
        flipflops += registers[kind]
    if (cells < 1000 || cells > 42000 || memories != 0 || latches != 0 ||
        flipflops == 0 || flipflops > 18000) {
        printf "unexpected synthesis result: cells=%d ff_entries=%d memories=%d latches=%d\n",
               cells, flipflops, memories, latches > "/dev/stderr"
        exit 1
    }
    printf "generic synthesis verified: %d cells including %d flip-flops, no latches or unmapped memories\n", cells, flipflops
}
