# source lists shared by the experiment scripts (paths from the repository root)
ENGINE="src/engine_slice.v src/tx_pipeline.v src/crc_serial.v src/stuff_tracker.v src/nrzi_encoder.v src/rx_pipeline.v src/bit_destuffer.v src/nrzi_decoder.v"
BLOCK="src/engine_block.v src/tick_gen.v src/table_mem.v src/byte_fifo.v $ENGINE"
CHIP="src/project.v src/host_spi_slave.v src/host_regs.v src/pin_matrix.v $BLOCK"
