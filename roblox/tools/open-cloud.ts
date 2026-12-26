// What the upload tools share of Roblox's Open Cloud Assets API: requests that wait out
// its rate limit, waiting for an upload's processing, and running several at once.
export const API = "https://apis.roblox.com/assets/v1";
// How long one upload's processing may take before its tool gives up.
export const OPERATION_LIMIT_MS = 180_000;
// Uploads in flight together: each waits on Roblox far longer than it sends.
export const UPLOADS_AT_ONCE = 6;
// The wait between two looks at an operation grows from the first to the last of these,
// so that quick uploads return soon and many slow ones stay far below the rate limit.
const FIRST_POLL_MS = 2_000;
const LAST_POLL_MS = 10_000;
const POLL_GROWTH = 1.5;
// How long a rate-limited request keeps trying, and its first wait when Roblox names none.
const RATE_LIMIT_PATIENCE_MS = 120_000;
const FIRST_RETRY_MS = 2_000;

/** Sends a request with the key and returns its JSON, waiting whenever it is rate limited. */
export async function request(url: string, init: RequestInit, key: string): Promise<any> {
  let waited = 0;
  let backoff = FIRST_RETRY_MS;
  while (true) {
    const response = await fetch(url, { ...init, headers: { ...init.headers, "x-api-key": key } });
    const text = await response.text();
    if (response.ok) return text ? JSON.parse(text) : {};
    const named = Number(response.headers.get("retry-after")) * 1000;
    const wait = named > 0 ? named : backoff;
    if (response.status !== 429 || waited + wait > RATE_LIMIT_PATIENCE_MS) {
      throw new Error(`${init.method ?? "GET"} ${url}: ${response.status} ${text}`);
    }
    await Bun.sleep(wait);
    waited += wait;
    if (wait !== named) backoff *= 2;
  }
}

/** Waits for an upload's operation to finish and returns its asset. */
export async function finish(operation: any, key: string): Promise<any> {
  const started = Date.now();
  let poll = FIRST_POLL_MS;
  while (!operation.done) {
    if (Date.now() - started > OPERATION_LIMIT_MS) {
      throw new Error(`${operation.path} did not finish in ${OPERATION_LIMIT_MS / 1000} s`);
    }
    await Bun.sleep(poll);
    poll = Math.min(poll * POLL_GROWTH, LAST_POLL_MS);
    operation = await request(`${API}/${operation.path}`, {}, key);
  }
  if (operation.error) throw new Error(`${operation.path}: ${JSON.stringify(operation.error)}`);
  return operation.response;
}

/**
 * Runs `work` on every item, at most `limit` at a time, in order. After a failure nothing
 * new starts, but what is already under way finishes, so the caller can record it; then
 * the first failure is thrown.
 */
export async function atOnce<Item>(
  items: readonly Item[],
  limit: number,
  work: (item: Item) => Promise<void>,
): Promise<void> {
  const failures: unknown[] = [];
  let next = 0;
  const worker = async () => {
    while (next < items.length && failures.length === 0) {
      try {
        await work(items[next++]);
      } catch (error) {
        failures.push(error);
      }
    }
  };
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, worker));
  if (failures.length > 0) throw failures[0];
}
