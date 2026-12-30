/** F6.45: the sections of a return, in words. */
import { msg } from '../../core/lang';
export const SECTIONS: Record<string, string> = {
  collected: msg('Sales'), exempt_with_deduction: msg('Exempt sales, with deduction'), exempt_without_deduction: msg('Exempt sales, without deduction'), export: msg('Exports'), suspension: msg('Sales in suspension'),
  deductible_goods: msg('Deducted, goods and services'), deductible_assets: msg('Deducted, assets'),
};
