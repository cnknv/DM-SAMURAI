// SPDX-License-Identifier: AGPL-3.0-or-later
// The icons the app uses: Bootstrap Icons (MIT), inlined one by one so only these ship.
// To add one: find it at icons.getbootstrap.com, import its .svg?raw here and give it a name.
import home from 'bootstrap-icons/icons/house.svg?raw';
import car from 'bootstrap-icons/icons/car-front.svg?raw';
import deals from 'bootstrap-icons/icons/receipt.svg?raw';
import customers from 'bootstrap-icons/icons/people.svg?raw';
import rooftop from 'bootstrap-icons/icons/shop.svg?raw';
import users from 'bootstrap-icons/icons/person-gear.svg?raw';
import rooftops from 'bootstrap-icons/icons/buildings.svg?raw';
import add from 'bootstrap-icons/icons/plus-lg.svg?raw';
import sell from 'bootstrap-icons/icons/tag.svg?raw';
import trash from 'bootstrap-icons/icons/trash3.svg?raw';
import finalize from 'bootstrap-icons/icons/check2-circle.svg?raw';
import cancel from 'bootstrap-icons/icons/x-circle.svg?raw';
import person from 'bootstrap-icons/icons/person.svg?raw';
import password from 'bootstrap-icons/icons/key.svg?raw';
import twoFactor from 'bootstrap-icons/icons/shield-lock.svg?raw';
import dark from 'bootstrap-icons/icons/moon-stars.svg?raw';
import light from 'bootstrap-icons/icons/sun.svg?raw';
import signOut from 'bootstrap-icons/icons/box-arrow-right.svg?raw';
import upload from 'bootstrap-icons/icons/upload.svg?raw';
import plug from 'bootstrap-icons/icons/plug.svg?raw';
import email from 'bootstrap-icons/icons/envelope.svg?raw';
import sms from 'bootstrap-icons/icons/chat-dots.svg?raw';
import leads from 'bootstrap-icons/icons/person-plus.svg?raw';
import paperwork from 'bootstrap-icons/icons/file-earmark-text.svg?raw';
import print from 'bootstrap-icons/icons/printer.svg?raw';
import loans from 'bootstrap-icons/icons/cash-stack.svg?raw';
import copy from 'bootstrap-icons/icons/copy.svg?raw';
import download from 'bootstrap-icons/icons/download.svg?raw';
import facebook from 'bootstrap-icons/icons/facebook.svg?raw';
import service from 'bootstrap-icons/icons/wrench-adjustable.svg?raw';
import parts from 'bootstrap-icons/icons/box-seam.svg?raw';
import suppliers from 'bootstrap-icons/icons/truck.svg?raw';
import appointments from 'bootstrap-icons/icons/calendar-event.svg?raw';
import reports from 'bootstrap-icons/icons/bar-chart-line.svg?raw';
import edit from 'bootstrap-icons/icons/pencil.svg?raw';
import titles from 'bootstrap-icons/icons/card-heading.svg?raw';
import accounting from 'bootstrap-icons/icons/journal-text.svg?raw';

export const ICONS = {
  home: home,
  car: car,
  deals: deals,
  customers: customers,
  rooftop: rooftop,
  users: users,
  rooftops: rooftops,
  add: add,
  sell: sell,
  delete: trash,
  finalize: finalize,
  cancel: cancel,
  person: person,
  password: password,
  'two-factor': twoFactor,
  dark: dark,
  light: light,
  'sign-out': signOut,
  upload: upload,
  plug: plug,
  email: email,
  sms: sms,
  leads: leads,
  paperwork: paperwork,
  print: print,
  loans: loans,
  copy: copy,
  download: download,
  reports: reports,
  accounting: accounting,
  edit: edit,
  titles: titles,
  facebook: facebook,
  service: service,
  parts: parts,
  suppliers: suppliers,
  appointments: appointments,
} as const;
export type IconName = keyof typeof ICONS;
