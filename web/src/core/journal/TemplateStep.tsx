import { formatAmount, formatDate, type Amount } from '../format';
import { CrossIcon, EqualsIcon, PlusIcon } from '../icons';
import { Refusal } from '../Pages';
import { firstName, initials, type Session } from '../session/session';
import { Combo } from './Combo';
import { asRead, Cell, Leaving } from './DraftEditor';
import { accountText, dropsTyped, newItem, paramsOf, templateStep, type Form, type Option, type Template, type TypedItem, type TypedTemplate, type Work } from './draft';
import { amountArg, dateArg } from './JournalList';
import { LineRows, type Line } from './rows';
import { useCheck } from './useCheck';
import { sayDb, tr } from '../lang';

/** C6.48: core.template_check(). */
type Preview = { debit: Amount; credit: Amount; balanced: boolean; lines: Line[] };

/** The name of an account a template asks for, from its parameter: `expense` → Expense account. */
const asked = (param: string) => tr(`${param.charAt(0).toUpperCase()}${param.slice(1).replaceAll('_', ' ')} account`);

/** F3.24: a draft from a template: each one drawn as the T it books, its few fields, and the lines it gives before
 * anything is written. */
export function TemplateStep({ work, step, form, session, busy, leaving, onWork, onDrop, onBlank, onBack, onStay, onLeave, onMake }: {
  work: Work; step: TypedTemplate; form: Form; session: Session; busy: boolean; leaving: boolean; onWork: (f: (w: Work) => Work) => void;
  onDrop: (go: () => void) => void; onBlank: () => void; onBack: () => void; onStay: () => void; onLeave: () => void; onMake: (code: string, params: string) => void;
}) {
  const t = form.templates.find((x) => x.code === step.code);
  const params = t ? paramsOf(t, step, work.sheet.document?.id ?? null) : null;
  const check = useCheck<Preview>('template_check', params === null ? null : JSON.stringify({ code: step.code, params: JSON.parse(params) as unknown }), busy);
  const lines = params === null ? null : check.answer;
  const change = (more: Partial<TypedTemplate>) => { onWork((w) => (w.template ? { ...w, template: { ...w.template, ...more } } : w)); };
  const changeItem = (key: number, more: Partial<TypedItem>) => {
    onWork((w) => (w.template ? { ...w, template: { ...w.template, items: w.template.items.map((i) => (i.key === key ? { ...i, ...more } : i)) } } : w));
  };
  // what the other template shares is kept; what it has no place for is left once its maker says so
  const pick = (x: Template) => {
    if (!t || x.code === step.code || busy) return;
    const go = () => { onWork((w) => ({ ...w, template: templateStep(x, form, { ...step, ...(x.party === t.party ? {} : { party: { text: '', id: null } }) }) })); };
    if (dropsTyped(t, step, x, form)) onDrop(go);
    else go();
  };
  const journals = form.journals.filter((j) => j.kind === t?.kind);
  const parties: Option[] = form.parties.filter((p) => t?.party === 'any' || p.kind === 'both' || p.kind === t?.party).map((p) => ({ id: p.id, text: p.name }));
  const taxes: Option[] = form.tax_codes.map((c) => ({ id: c.code, text: c.code, hint: sayDb(c.label) }));
  const under = (prefix: string): Option[] => form.accounts.filter((a) => a.number.startsWith(prefix)).map((a) => ({ id: a.number, text: accountText(a.number, a.label) }));

  return (
    <>
      <section className="cal ed" aria-label={tr('From a template')}>
        <div className="cal-head">
          <span className="lhead">{tr('From a template')}</span>
          <button type="button" className="clear" onClick={onBlank}>{tr('Blank draft')}</button>
        </div>
        <div className="tpl" role="group" aria-label={tr('Templates')}>
          {form.templates.map((x) => (
            <button key={x.code} type="button" className="tpl-c" aria-pressed={x.code === step.code}
              onClick={() => { pick(x); }}>
              {sayDb(x.label)}
              <span className="tpl-t mono">
                <span>{x.debit.map((a) => <span key={a}>{a}</span>)}</span><span>{x.credit.map((a) => <span key={a}>{a}</span>)}</span>
              </span>
            </button>
          ))}
        </div>
        {t ? (
          <>
            <div className="cal-rule tpl-rule"></div>
            <div className="ed-fields tpl-f">
              {t.party === null ? null : (
                <Cell label={t.party === 'customer' ? tr('Customer') : t.party === 'supplier' ? tr('Supplier') : tr('Party')} size="ed-w">{(id) => (
                  <Combo id={id} className="ed-pick" value={step.party} options={parties} autoFocus onChange={(party) => { change({ party }); }} />)}</Cell>
              )}
              {journals.length > 1 ? (
                <Cell label={tr('Journal')} size="ed-s">{(id) => (
                  <select id={id} value={step.journal} onChange={(e) => { change({ journal: e.target.value }); }}>
                    {journals.map((j) => <option key={j.code} value={j.code}>{sayDb(j.label)}</option>)}
                  </select>)}</Cell>
              ) : null}
              <Cell label={tr('Date')} size="ed-d">{(id) => (
                <input id={id} value={step.date} inputMode="numeric" placeholder={tr('dd/mm/yyyy')} aria-invalid={typeof dateArg(step.date) !== 'string'} onChange={(e) => { change({ date: e.target.value }); }} />)}</Cell>
              <Cell label={tr('Piece reference')} size="ed-p">{(id) => <input id={id} value={step.piece} placeholder={tr('Paper number')} onChange={(e) => { change({ piece: e.target.value }); }} />}</Cell>
              <Cell label={tr('Label')} size="ed-w">{(id) => <input id={id} value={step.label} placeholder={sayDb(t.label)} onChange={(e) => { change({ label: e.target.value }); }} />}</Cell>
            </div>
            {step.items.map((i, k) => (
              <div key={i.key} className="ed-fields tpl-f" role="group" aria-label={tr`Amount ${k + 1}`}>
                {t.accounts.map((a) => (
                  <Cell key={a.param} label={asked(a.param)} size="ed-w">{(id) => (
                    <Combo id={id} className="ed-pick" value={i.accounts[a.param] ?? { text: '', id: null }} options={under(a.prefix)}
                      onChange={(c) => { changeItem(i.key, { accounts: { ...i.accounts, [a.param]: c } }); }} />)}</Cell>
                ))}
                <Cell label={t.items ? tr('Before TVA') : tr('Amount')} size="ed-p">{(id) => (
                  <input id={id} className="mono amt" value={i.amount} inputMode="decimal" placeholder="0,00" aria-invalid={amountArg(i.amount) === undefined}
                    onChange={(e) => { changeItem(i.key, { amount: e.target.value }); }} onBlur={() => { changeItem(i.key, { amount: asRead(i.amount) }); }} />)}</Cell>
                {t.tva ? (
                  <Cell label={tr('TVA code')} size="ed-d">{(id) => <Combo id={id} className="ed-pick" value={i.tax} options={taxes} onChange={(tax) => { changeItem(i.key, { tax }); }} />}</Cell>
                ) : null}
                {step.items.length > 1 ? (
                  <button type="button" className="ed-x" aria-label={tr`Remove amount ${k + 1}`} onClick={() => { change({ items: step.items.filter((x) => x.key !== i.key) }); }}><CrossIcon /></button>
                ) : null}
              </div>
            ))}
            {t.items ? <button type="button" className="t-link tpl-more" onClick={() => { change({ items: [...step.items, newItem(t, form)] }); }}><PlusIcon />{tr('Another amount')}</button> : null}
          </>
        ) : null}
      </section>
      <aside aria-label={tr('Preview')} className="sel">
        <article className="sel-card draft">
          <div className="sel-head">
            <h2 className="sel-party">{step.party.id === null ? sayDb(t?.label ?? '') : step.party.text}</h2>
            <span className="maker" title={tr`Draft by ${firstName(session.fullName)}`}>{initials(session.fullName)}</span>
          </div>
          <div className="sel-meta mono"><span>{step.piece}</span><span>{typeof dateArg(step.date) === 'string' ? formatDate(dateArg(step.date) as never) : ''}</span></div>
          {lines ? (
            <div className={check.fresh ? 'lines mono' : 'lines mono ed-old'}>
              <div className="line line-head"><span className="line-name">{step.label.trim() || sayDb(t?.label ?? '')}</span><span className="line-amt">{tr('debit')}</span><span className="line-amt">{tr('credit')}</span></div>
              <LineRows lines={lines.lines} />
              <div className="line line-total">
                <span>{lines.balanced ? <span className="line-mark" role="img" aria-label={tr('Debit equals credit')}><EqualsIcon size={10} stroke="2.8" /></span> : null}</span>
                <span className="line-amt">{formatAmount(lines.debit)}</span><span className="line-amt">{formatAmount(lines.credit)}</span>
              </div>
            </div>
          ) : check.refused && params !== null ? <Refusal sentence={check.refused.sentence} code={check.refused.code} /> : null}
          {leaving ? <Leaving onStay={onStay} onLeave={onLeave} /> : (
            <div className="sel-actions">
              <button type="button" className="j-out" onClick={onBack}>{tr('Cancel')}</button>
              <button type="button" className="j-outv" disabled={busy || params === null} onClick={() => { if (params !== null) onMake(step.code, params); }}>{tr('Make the draft')}</button>
            </div>
          )}
        </article>
      </aside>
    </>
  );
}
