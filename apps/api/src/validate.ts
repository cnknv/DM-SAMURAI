// SPDX-License-Identifier: AGPL-3.0-or-later
// Input checks shared by the routes. Money stays a string end to end (CLAUDE.md rule 1).
import { money } from '@dmsamurai/shared/money';
import { isCalendarDate } from '@dmsamurai/shared/dates';
import type { FastifyReply } from 'fastify';
import { z } from 'zod';

/** Money or a rate as a string: 0..max with at most `decimals` places. */
export const amount = (max: string, decimals = 2) =>
  z.string().trim().refine((v) => {
    try {
      const m = money(v);
      return m.gte(0) && m.lte(max) && m.decimalPlaces() <= decimals;
    } catch {
      return false;
    }
  }, `must be a number from 0 to ${max}`);

/** A calendar date, 'YYYY-MM-DD'. */
export const calendarDate = z.string().refine(isCalendarDate, 'must be a date (YYYY-MM-DD)');

/** 400 with one message per field, in the shape the web app maps onto its inputs. */
export function badInput(reply: FastifyReply, error: z.ZodError) {
  return reply.code(400).send({
    error: 'invalid_input',
    issues: error.issues.map((i) => ({ path: i.path.join('.'), message: i.message })),
  });
}
