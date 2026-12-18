// One place for the Staff app deep links that alert messages carry (plan staff-gaps 2d: every message leads to its fix).
// Same host and repo as STAFF_URL in telegram-expense/block.ts and BANK_PAGE in staffpay.ts. Routes are hash routes the app has:
// #system, #weather, #manage/money, #tasks, #calendar/house.
export const STAFF_APP = 'https://cascadereservations-del.github.io/Cascade-Staff/';
export const STAFF_ROUTES = ['system', 'weather', 'manage/money', 'tasks', 'calendar/house'] as const;
export type StaffRoute = typeof STAFF_ROUTES[number];
export const staffLink = (route: StaffRoute): string => `${STAFF_APP}#${route}`;
