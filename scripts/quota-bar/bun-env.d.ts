// ponytail: the repo ships no @types/bun; declare just the runtime bits the CLI uses.
declare const process: {
  env: Record<string, string | undefined>;
  argv: string[];
  stdout: { write(chunk: string): boolean };
  exit(code?: number): never;
};
interface ImportMeta {
  main: boolean;
}
