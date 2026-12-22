# Read the search model from its file

This replaces the half precision word table in [2026-12-19](2026-12-19-store-exact-bge-word-weights-in-half-precision.md). It covers the same path: the compiled English model on macOS 26, which Recall picks by default on Macs with 16 GB or more. The lighter model is unchanged.

The search helper copied every weight out of the model file into its own memory and kept them there. The file is already mapped, so most of the copy isn't needed. Word rows are now read from the map. The large weight tables in each layer are passed to the graph as arguments that point into the map. Small tables, such as biases and layer norms, are still built into the graph.

**The vectors must stay the same, bit for bit.** Transcript rows each store their own vector as 16-bit numbers. Two rows with the same words tie, and the newest comes first. If a new vector differed in its last bits, an old copy and a new copy of the same line could stop tying, and the older one could come first. Mapped and copied weights only gave the same bits when a table was used on several rows at once. The last layer runs four of its six large tables on a single row, so it still builds those four into its graph, at a cost of about 6 MB, and maps only the key and value tables. Texts of two or three tokens, such as a spoken "Okay", also differed when mapped. For those, each layer is built with copied weights, used once and dropped. A test compares the mapped and copied graphs bit for bit. Run it on a physical Mac after any change here: virtual Macs matched with only two of those four tables copied, and an M5 Max did not.

**What was measured.** Five virtual Macs with 10 GB of memory, forced onto the larger model, with generated text. Five runs of each version took turns on each Mac. These are middle values:

| | Before | After |
|---|---:|---:|
| Memory just after loading | 127 MB | 19 MB |
| Memory after use, including one-word texts | 130 MB | 35 MB |
| Highest memory | 146 MB | 50 MB |
| CPU for a screen text | 51 to 54 ms | up to 2 ms more |
| Time for a short search | 3.1 ms | 3.3 ms |
| Time for a one-word text | 2.8 ms | 8 to 9 ms |

Without one-word texts, memory after use was about 20 MB. On three more virtual Macs, 2,310 vectors matched the old ones bit for bit, and 300 searches gave the same 20 results in the same order, including new searches over old vectors. No physical Mac has been measured. Another chip or macOS version could round differently, so run the bit for bit test there too.

**What the smaller number means.** Mapped pages still use RAM while the helper works. macOS can drop them without writing to swap, because the file has them. After that, the next search reads them from disk again.

**Safety.** `ModelFile` checks the type, shape, range, length and alignment of a table before it hands out a pointer, and `BGEGraph` keeps the map for as long as it lives. A table that fails a check stops this path, and the original engine loads instead. The same happens if a graph can't be built for a short text, and that helper then keeps the original engine until it restarts. Deleting the model folder doesn't affect a running helper on a local disk. Cutting the file short in place, or a disk read error, can now crash a running helper. Recall starts it again, but a damaged file stays damaged, and meaning search stays off until someone removes the damaged model folder, so that Recall downloads it again. Keyword search still works. Recall doesn't write to a model file after it has checked the download.
