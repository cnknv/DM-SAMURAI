// SPDX-License-Identifier: AGPL-3.0-or-later
import { describe, expect, it } from 'vitest';
import { parseCsv, toCsv } from './csv.js';

describe('csv', () => {
  it('reads quotes, commas, escaped quotes, CRLF, a BOM and skips blank lines', () => {
    expect(parseCsv('﻿a,b,c\r\n"x, y","say ""hi""",\r\n\r\n1,"two\nlines",3')).toEqual([
      ['a', 'b', 'c'], ['x, y', 'say "hi"', ''], ['1', 'two\nlines', '3'],
    ]);
  });
  it('round-trips', () => {
    const rows = [['VIN', 'Note'], ['1HG', 'a "b", c']];
    expect(parseCsv(toCsv(rows))).toEqual(rows);
  });
});
