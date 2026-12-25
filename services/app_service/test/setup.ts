import { afterAll } from "vitest";
import { closeRuntime } from "./runtime";

afterAll(() => closeRuntime());
