// The amount each stay gets from one Airbnb payout e-mail. Pure, so it is tested without the handler.
// Each Home line carries its own amount, so the total is never divided evenly between stays.
export interface SplitLine { amount: number; line_type: string; confirmation_code?: string }

export function payoutByStay(total: number, lines: SplitLine[]): Map<string, number | null> {
  const home = lines.filter((l) => l.line_type === 'Home' && l.confirmation_code);
  const codes = [...new Set(home.map((l) => l.confirmation_code!))];
  // One stay keeps the whole payout (adjustments included), as before.
  if (codes.length === 1) return new Map([[codes[0], total]]);
  // Two or more: the sum of that stay's lines. null = no readable amount; the caller leaves payout_amount alone.
  return new Map(codes.map((code) => {
    const amounts = home.filter((l) => l.confirmation_code === code).map((l) => l.amount);
    if (!amounts.every((a) => typeof a === 'number' && Number.isFinite(a))) return [code, null] as const;
    return [code, Math.round(amounts.reduce((s, a) => s + a, 0) * 100) / 100] as const;
  }));
}
