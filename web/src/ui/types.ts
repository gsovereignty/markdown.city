export interface DraftController {
  save(): Promise<boolean>;
  discard(): void;
  toggleMode(): void;
  isDirty(): boolean;
}
