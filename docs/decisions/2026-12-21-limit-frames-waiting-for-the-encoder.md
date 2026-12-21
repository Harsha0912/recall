# Limit the pixel bytes waiting for the encoder

A frame count gives the same weight to small and large displays. When the encoder falls behind, several batches can accumulate after their checks have finished. The upstream hold no longer owns those frames.

The inbox keeps the existing count limit and gives waiting pixel buffers their own 256 MiB budget. This matches the hold's allowance so an empty inbox can accept a complete released batch. Each frame costs the data size reported by Core Video, including row padding. The hold and the frame already handed to the reader have separate lifetimes.

If a new arrival would exceed either limit, the inbox removes the fewest oldest frames needed and reports each loss as “saving fell behind”. The remaining frames keep their order and timestamps. Under sustained overload, this trades some older samples for a smaller backlog. A frame larger than the entire budget can wait alone so the newest sample still reaches the reader. The next arrival replaces it if it is still waiting.

Finishing stops further arrivals and lets the reader drain the queue. Cancelling a waiting reader ends delivery. Neither path counts a late arrival as an overload drop.
