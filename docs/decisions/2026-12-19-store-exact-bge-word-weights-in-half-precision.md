# Read exact BGE word weights directly into smaller storage

Replaced on December 21, 2026 by [reading the model from its file](2026-12-21-read-search-model-from-its-file.md).

Only the macOS 26 compiled English model uses this path. Check the little-endian Safetensors header length before decoding. Let Safetensors validate the file, then check the type, shape, range and length of the word tensor. The offset applies to the bytes after the header.

Read potentially unaligned Float values from the file during initialization. Accumulate the largest unsigned magnitude bit pattern and the bitwise differences after widening. Infinity and all NaN payloads have magnitude bits at least as large as positive infinity. A single final check lets the compiler vectorize the loop. Keep a half-width table only when every value is finite and widens to its original Float bit pattern. Otherwise load the complete original array. A pointer into the file never survives initialization. The selected weights widen before the existing Float additions in their original order. Search indexes, model assets, encoder layers and normalization stay unchanged.

The table contains 30,522 rows of 384 weights. Compact storage removes 23,440,896 bytes of retained elements. Constructing a full Float array first can increase the process footprint even after that array is released. Check process footprint after load, startup cost and vector bits independently. The fallback can incur extra loading work when a late value needs the original precision.
