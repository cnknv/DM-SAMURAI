// SPDX-License-Identifier: AGPL-3.0-or-later
import { describe, expect, it } from 'vitest';
import { bodyStyle, bodyStyleLabel, csvCell, csvRow, drivetrain, fuelType, listingDescription, listingTitle, transmission, type FeedVehicle } from './vehicle-feed.js';

const car: FeedVehicle = {
  vin: '4T1B11HK5KU123456', stock_number: 'A1042', model_year: 2019, make: 'Toyota', model: 'Camry', trim: 'SE',
  body_style: 'Sedan/Saloon', exterior_color: 'Silver', interior_color: 'Black', engine: '2.5L 4cyl',
  transmission: '8-Speed Automatic', drivetrain: 'FWD', fuel_type: 'gas', title_brand: 'clean', odometer_in: 45210, list_price: '17995.00',
};

describe('vehicle feed', () => {
  it('maps NHTSA body styles to Meta values', () => {
    expect(bodyStyle('Sedan/Saloon')).toBe('SEDAN');
    expect(bodyStyle('Sport Utility Vehicle (SUV)/Multi-Purpose Vehicle (MPV)')).toBe('SUV');
    expect(bodyStyle('Crossover Utility Vehicle (CUV)')).toBe('CROSSOVER');
    expect(bodyStyle('Minivan')).toBe('MINIVAN');
    expect(bodyStyle('Van')).toBe('VAN');
    expect(bodyStyle('Pickup')).toBe('TRUCK');
    expect(bodyStyle('Hatchback/Liftback/Notchback')).toBe('HATCHBACK');
    expect(bodyStyle('Convertible/Cabriolet')).toBe('CONVERTIBLE');
    expect(bodyStyle(null)).toBe('OTHER');
    expect(bodyStyleLabel('Pickup')).toBe('Truck');
    expect(bodyStyleLabel('Sport Utility Vehicle (SUV)')).toBe('SUV');
  });

  it('maps fuel, transmission and drivetrain, leaving unknowns blank', () => {
    expect(fuelType('phev')).toBe('HYBRID');
    expect(fuelType('ev')).toBe('ELECTRIC');
    expect(fuelType(null)).toBe('OTHER');
    expect(transmission('CVT')).toBe('Automatic');
    expect(transmission('6-Speed Manual')).toBe('Manual');
    expect(transmission(null)).toBe('');
    expect(drivetrain('4WD/4-Wheel Drive/4x4')).toBe('4X4');
    expect(drivetrain('AWD/All-Wheel Drive')).toBe('AWD');
    expect(drivetrain('weird')).toBe('');
  });

  it('writes the listing title and text', () => {
    expect(listingTitle(car)).toBe('2019 Toyota Camry SE');
    expect(listingDescription({ ...car, title_brand: 'rebuilt' }, ' Financing available. ')).toBe(
      '2019 Toyota Camry SE\n\n45,210 miles · Automatic · FWD · Gasoline\nExterior: Silver · Interior: Black\n'
      + 'Engine: 2.5L 4cyl\nTitle: Rebuilt\nVIN: 4T1B11HK5KU123456 · Stock #A1042\n\nFinancing available.');
    expect(listingDescription({ ...car, odometer_in: null, engine: null, interior_color: null })).toBe(
      '2019 Toyota Camry SE\n\nAutomatic · FWD · Gasoline\nExterior: Silver\nVIN: 4T1B11HK5KU123456 · Stock #A1042');
  });

  it('quotes CSV cells that need it', () => {
    expect(csvCell('plain')).toBe('plain');
    expect(csvCell('a, b')).toBe('"a, b"');
    expect(csvCell('say "hi"')).toBe('"say ""hi"""');
    expect(csvCell('two\nlines')).toBe('"two\nlines"');
    expect(csvCell(null)).toBe('');
    expect(csvRow(['x', 1, null, 'y,z'])).toBe('x,1,,"y,z"');
  });
});
