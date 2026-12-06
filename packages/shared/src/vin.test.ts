// SPDX-License-Identifier: AGPL-3.0-or-later
import { expect, it } from 'vitest';
import { fromVpic } from './vin.js';

it('turns a vPIC answer into form fields', () => {
  expect(fromVpic({ ModelYear: '2018', Make: 'TOYOTA', Model: 'Camry', Trim: 'L/LE/SE/XLE', BodyClass: 'Sedan/Saloon', ErrorCode: '1', ErrorText: '1 - Check Digit (9th position) does not calculate properly' }))
    .toEqual({ modelYear: 2018, make: 'Toyota', model: 'Camry', trim: '', bodyStyle: 'Sedan', warning: 'Check Digit (9th position) does not calculate properly' });
  expect(fromVpic({ ModelYear: '2020', Make: 'MERCEDES-BENZ', Model: 'GLC', Trim: 'AMG', BodyClass: 'Sport Utility Vehicle (SUV)/Multi-Purpose Vehicle (MPV)', ErrorCode: '0' }))
    .toEqual({ modelYear: 2020, make: 'Mercedes-Benz', model: 'GLC', trim: 'AMG', bodyStyle: 'Sport Utility Vehicle (SUV)', warning: null });
  expect(fromVpic({ Make: 'BMW', ModelYear: '' })).toMatchObject({ make: 'BMW', modelYear: null });
});
