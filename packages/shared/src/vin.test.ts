// SPDX-License-Identifier: AGPL-3.0-or-later
import { expect, it } from 'vitest';
import { fromVpic } from './vin.js';

const base = { ModelYear: '2020', Make: 'FORD', Model: 'F-150', ErrorCode: '0' };

it('turns a vPIC answer into form fields', () => {
  expect(fromVpic({ ModelYear: '2018', Make: 'TOYOTA', Model: 'Camry', Trim: 'L/LE/SE/XLE', BodyClass: 'Sedan/Saloon', ErrorCode: '1', ErrorText: '1 - Check Digit (9th position) does not calculate properly' }))
    .toEqual({ modelYear: 2018, make: 'Toyota', model: 'Camry', trim: '', bodyStyle: 'Sedan', engine: '', drivetrain: '', fuelType: '', warning: 'Check Digit (9th position) does not calculate properly' });
  expect(fromVpic({ ModelYear: '2020', Make: 'MERCEDES-BENZ', Model: 'GLC', Trim: 'AMG', BodyClass: 'Sport Utility Vehicle (SUV)/Multi-Purpose Vehicle (MPV)', ErrorCode: '0' }))
    .toEqual({ modelYear: 2020, make: 'Mercedes-Benz', model: 'GLC', trim: 'AMG', bodyStyle: 'Sport Utility Vehicle (SUV)', engine: '', drivetrain: '', fuelType: '', warning: null });
  expect(fromVpic({ Make: 'BMW', ModelYear: '' })).toMatchObject({ make: 'BMW', modelYear: null });
});

it('reads engine, drivetrain and fuel', () => {
  expect(fromVpic({ ...base, DisplacementL: '3.4999', EngineCylinders: '6', Turbo: 'Yes', DriveType: '4WD/4-Wheel Drive/4x4', FuelTypePrimary: 'Gasoline' }))
    .toMatchObject({ engine: '3.5L 6-cyl Turbo', drivetrain: '4WD', fuelType: 'gas' });
  expect(fromVpic({ ...base, DriveType: 'AWD/All-Wheel Drive', FuelTypePrimary: 'Electric', ElectrificationLevel: 'BEV (Battery Electric Vehicle)' }))
    .toMatchObject({ engine: '', drivetrain: 'AWD', fuelType: 'ev' });
  expect(fromVpic({ ...base, DisplacementL: '2.5', EngineCylinders: '4', DriveType: '4x2', FuelTypePrimary: 'Gasoline', ElectrificationLevel: 'Strong HEV (Hybrid Electric Vehicle)' }))
    .toMatchObject({ engine: '2.5L 4-cyl', drivetrain: '4x2', fuelType: 'hybrid' });
  expect(fromVpic({ ...base, FuelTypePrimary: 'Gasoline', ElectrificationLevel: 'PHEV (Plug-in Hybrid Electric Vehicle)' }).fuelType).toBe('phev');
  expect(fromVpic({ ...base, FuelTypePrimary: 'Gasoline', ElectrificationLevel: 'Mild HEV (Hybrid Electric Vehicle)' }).fuelType).toBe('gas');
  expect(fromVpic({ ...base, FuelTypePrimary: 'Diesel' }).fuelType).toBe('diesel');
  expect(fromVpic({ ...base, FuelTypePrimary: 'Compressed Natural Gas (CNG)' }).fuelType).toBe('other');
});
