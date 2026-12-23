/** exiftool name of a document property → its key in the PDF (separate, so the interface does not load the PDF code). */
export const pdfFields: Record<string, string> = { Title: 'Title', Author: 'Author', Subject: 'Subject', Keywords: 'Keywords',
  Creator: 'Creator', Producer: 'Producer', CreateDate: 'CreationDate', ModifyDate: 'ModDate' }
