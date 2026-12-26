// Read back this app's next Metal drawable only. The unique request number is
// also the PNG suffix, so another run's cached image cannot fulfill a request.
static atomic_uint_fast64_t deckFrameRequest;
__attribute__((visibility("default"))) BOOL DeckLabFrame(uint64_t request) {
    if (!request || !captureFrames) return NO;
    atomic_store(&deckFrameRequest, request);
    return YES;
}

static uint64_t DeckTakeFrameRequest(void) {
    return atomic_exchange(&deckFrameRequest, 0);
}
