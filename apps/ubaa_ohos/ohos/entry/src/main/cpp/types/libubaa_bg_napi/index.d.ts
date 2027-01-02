export function runPoll(configDir: string, grantJson: ArrayBuffer | Uint8Array,
  expectedGrantSha256Hex: string, nowMs: number, budgetMs: number): Promise<string>;
export function ackDeliveries(configDir: string, grantJson: ArrayBuffer | Uint8Array,
  expectedGrantSha256Hex: string, idsJson: string): Promise<boolean>;
export function revokeAccount(configDir: string, accountId: string): Promise<boolean>;
