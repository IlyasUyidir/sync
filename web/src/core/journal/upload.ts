// C17, F2.1, F3.7: a file goes up as it is; the database says what it is.
import type { Said } from '../api/action';
import { ApiError, rpc, uuidOf } from '../api/client';
import { msg } from '../lang';

export const FILES = 'application/pdf,image/jpeg,image/png';
// C17.1: a larger file is not sent; the edge would cut it off before the database could say why
const MOST = 5_242_880;
const TOO_LARGE: Said = { sentence: msg('Files up to 5 MB'), code: 'SYNC-DOC-02' };

/** The id of the document the file is now, or was already (C17.3). */
export async function upload(file: File): Promise<string> {
  if (file.size > MOST) throw new ApiError(413, 'PT413', TOO_LARGE.sentence, TOO_LARGE.code);
  return uuidOf(await rpc<unknown>('core', 'document_upload', file), 'document_upload');
}
