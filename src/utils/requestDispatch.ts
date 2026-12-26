type Result = {
  data: {ok?: boolean; dispatched?: number; notified?: number} | null;
  error: unknown;
};
type DispatchRpc = (name: 'dispatch_express_request' | 'notify_wave_1',
  args: Record<string, string | number | null>) => PromiseLike<Result>;

// A missing response does not imply zero deliveries. Retrying on another
// channel could send a duplicate after a timeout.
export async function dispatchSavedRequest(
  rpc: DispatchRpc,
  row: {id: string; latitude?: number | null; longitude?: number | null},
  fallback?: {latitude: number; longitude: number} | null,
): Promise<number | null> {
  const args = {p_request_id: row.id};
  try {
    const {data, error} = await rpc('dispatch_express_request', args);
    const count = data?.dispatched;
    if (error || data?.ok === false || count == null || !Number.isSafeInteger(count) || count < 0) return null;
    if (count > 0) return count;
    const point = row.latitude != null && row.longitude != null ? row : fallback;
    const wave = await rpc('notify_wave_1', {
      ...args, p_event_lat: point?.latitude ?? null,
      p_event_lng: point?.longitude ?? null, p_radius_km: 50,
    });
    const sent = wave.data?.notified;
    if (wave.error || wave.data?.ok === false || sent == null || !Number.isSafeInteger(sent) || sent < 0) return null;
    return sent;
  } catch {
    return null;
  }
}
