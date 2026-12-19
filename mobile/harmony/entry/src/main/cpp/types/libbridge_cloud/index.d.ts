export const waitPhase: (revision: number, millis: number) => Promise<void>;
export const privateNet: (command: string) => string;
export const windowPlayer: (op: string, ...fields: string[]) => string;
