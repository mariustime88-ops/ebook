import { createHash, randomBytes, randomUUID } from 'node:crypto';
import { createReadStream } from 'node:fs';
import {
  mkdir,
  open,
  rm,
} from 'node:fs/promises';
import path from 'node:path';
import { promisify } from 'node:util';
import bcrypt from 'bcryptjs';
import cors from 'cors';
import express from 'express';
import rateLimit from 'express-rate-limit';
import helmet from 'helmet';
import multer from 'multer';
import yauzl from 'yauzl';
import { z } from 'zod';
import { authenticate, requireRole, signAccessToken } from './auth.js';
import { HttpError, errorHandler, notFoundHandler } from './errors.js';

const openZip = promisify(yauzl.open);
const MAX_FILE_SIZE = 25 * 1024 * 1024;
const MAX_COVER_SIZE = 5 * 1024 * 1024;
const FILE_CHUNK_SIZE = 512 * 1024;
const registerSchema = z.object({
  email: z.string().trim().email().max(191).transform((value) => value.toLowerCase()),
  displayName: z.string().trim().min(2).max(120),
  password: z.string().min(8).max(128),
  accountType: z.enum(['reader', 'author']),
});

const loginSchema = z.object({
  email: z.string().trim().email().max(191).transform((value) => value.toLowerCase()),
  password: z.string().min(1).max(128),
});

const profileSchema = z.object({
  currentPassword: z.string().min(1).max(128),
  email: z.string().trim().email().max(191).transform((value) => value.toLowerCase()).optional(),
  newPassword: z.string().min(8).max(128).optional(),
}).refine(
  (value) => value.email !== undefined || value.newPassword !== undefined,
  { message: 'Modifiez l’adresse e-mail ou le mot de passe.' },
);

const resetRequestSchema = z.object({
  email: z.string().trim().email().max(191).transform((value) => value.toLowerCase()),
});
const resetPasswordSchema = z.object({
  token: z.string().regex(/^[a-f0-9]{64}$/),
  password: z.string().min(8).max(128),
});

const bookSchema = z.object({
  title: z.string().trim().min(2).max(200),
  description: z.string().trim().min(10).max(10000),
  categoryId: z.coerce.number().int().positive(),
  price: z.coerce.number().int().min(1).max(9999999999),
  currency: z.literal('XOF'),
});

const categorySchema = z.object({
  name: z.string().trim().min(2).max(100),
});

const categoryUpdateSchema = z.object({
  name: z.string().trim().min(2).max(100).optional(),
  isActive: z.boolean().optional(),
}).refine(
  (value) => value.name !== undefined || value.isActive !== undefined,
  { message: 'Modifiez le nom ou la visibilité de la catégorie.' },
);

const readerBookReviewSchema = z.object({
  rating: z.coerce.number().int().min(1).max(5),
  reviewText: z.string().trim().max(1000).default(''),
});

const readerProgressSchema = z.object({
  pdfPage: z.coerce.number().int().min(1).max(1000000),
  docxOffset: z.coerce.number().finite().min(0).max(1000000000),
  docxParagraph: z.coerce.number().int().min(0).max(1000000),
});

const reviewSchema = z.object({
  status: z.enum(['approved', 'rejected']),
  reviewNote: z.string().trim().max(1000).optional().default(''),
}).refine(
  (value) => value.status !== 'rejected' || value.reviewNote.length >= 5,
  { path: ['reviewNote'], message: 'Précisez le motif du refus.' },
);

const userStatusSchema = z.object({
  status: z.enum(['active', 'suspended']),
});

const commissionSchema = z.object({
  percent: z.number().finite().min(0).max(100),
});

function publicUser(user) {
  return {
    id: user.id,
    email: user.email,
    displayName: user.display_name,
    role: user.role,
    status: user.status,
  };
}

function parsePage(query) {
  const parsed = z.object({
    page: z.coerce.number().int().min(1).max(100000).default(1),
    limit: z.coerce.number().int().min(1).max(50).default(20),
    search: z.string().trim().max(100).default(''),
    categoryId: z.coerce.number().int().positive().optional(),
    fileType: z.enum(['pdf', 'docx']).optional(),
    minPrice: z.coerce.number().int().min(0).optional(),
    maxPrice: z.coerce.number().int().min(0).optional(),
    sort: z.enum(['newest', 'best_sellers']).default('newest'),
  }).refine(
    (value) =>
      value.minPrice === undefined ||
      value.maxPrice === undefined ||
      value.minPrice <= value.maxPrice,
    {
      path: ['maxPrice'],
      message: 'Le prix maximum doit être supérieur ou égal au prix minimum.',
    },
  ).parse(query);
  return {
    ...parsed,
    offset: (parsed.page - 1) * parsed.limit,
  };
}

function categorySlug(name) {
  return name
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-|-$/g, '');
}

function matchesSasPayPayment(payment, order, paymentId) {
  return String(payment.id) === String(paymentId)
    && Number(payment.requested_amount ?? payment.amount) === Number(order.amount)
    && payment.currency === order.currency
    && payment.flow_direction === 'INBOUND';
}

async function insertNotification(pool, {
  userId,
  eventKey,
  type,
  title,
  message,
  bookId = null,
}) {
  await pool.execute(
    `INSERT INTO platform_notifications
       (user_id, event_key, notification_type, title, message, book_id)
     VALUES (?, ?, ?, ?, ?, ?)
     ON DUPLICATE KEY UPDATE event_key = VALUES(event_key)`,
    [userId, eventKey, type, title, message, bookId],
  );
}

async function notifyPurchase(pool, { orderId, buyerId, bookId }) {
  const [books] = await pool.execute(
    `SELECT id, title, author_id
     FROM platform_books WHERE id = ? LIMIT 1`,
    [bookId],
  );
  const book = books[0];
  if (!book) return;

  await Promise.all([
    insertNotification(pool, {
      userId: buyerId,
      eventKey: `purchase-${orderId}`,
      type: 'purchase',
      title: 'Achat confirmé',
      message: `Votre achat de « ${book.title} » est confirmé.`,
      bookId,
    }),
    insertNotification(pool, {
      userId: book.author_id,
      eventKey: `purchase-${orderId}`,
      type: 'purchase',
      title: 'Nouveau livre vendu',
      message: `Votre livre « ${book.title} » vient d’être acheté.`,
      bookId,
    }),
  ]);
}

async function removeIfExists(filePath) {
  try {
    await rm(filePath);
  } catch (error) {
    if (error.code !== 'ENOENT') throw error;
  }
}

async function isDocxFile(filePath) {
  const archive = await openZip(filePath, {
    lazyEntries: true,
    autoClose: true,
    validateEntrySizes: true,
  });

  return new Promise((resolve, reject) => {
    let entries = 0;
    let hasDocument = false;
    let hasContentTypes = false;
    let settled = false;

    const finish = (result) => {
      if (settled) return;
      settled = true;
      resolve(result);
    };

    archive.on('error', (error) => {
      if (!settled) {
        settled = true;
        reject(error);
      }
    });
    archive.on('entry', (entry) => {
      entries += 1;
      if (entries > 10000) {
        archive.close();
        finish(false);
        return;
      }
      if (entry.fileName === 'word/document.xml') hasDocument = true;
      if (entry.fileName === '[Content_Types].xml') hasContentTypes = true;
      if (hasDocument && hasContentTypes) {
        archive.close();
        finish(true);
        return;
      }
      archive.readEntry();
    });
    archive.on('end', () => finish(hasDocument && hasContentTypes));
    archive.readEntry();
  });
}

async function identifyDocument(filePath) {
  const handle = await open(filePath, 'r');
  const signature = Buffer.alloc(8);
  let bytesRead;
  try {
    ({ bytesRead } = await handle.read(signature, 0, signature.length, 0));
  } finally {
    await handle.close();
  }

  if (bytesRead >= 5 && signature.subarray(0, 5).toString('ascii') === '%PDF-') {
    return 'pdf';
  }
  if (
    bytesRead >= 4 &&
    signature[0] === 0x50 &&
    signature[1] === 0x4b &&
    signature[2] === 0x03 &&
    signature[3] === 0x04 &&
    await isDocxFile(filePath)
  ) {
    return 'docx';
  }
  return null;
}

function createUploadMiddleware(stagingDirectory) {
  const storage = multer.diskStorage({
    destination: (_request, _file, callback) => callback(null, stagingDirectory),
    filename: (_request, _file, callback) => callback(null, `${randomUUID()}.upload`),
  });

  return multer({
    storage,
    limits: { fileSize: MAX_FILE_SIZE, files: 2, fields: 10 },
  }).fields([
    { name: 'file', maxCount: 1 },
    { name: 'cover', maxCount: 1 },
  ]);
}

async function identifyCoverImage(filePath) {
  const handle = await open(filePath, 'r');
  const signature = Buffer.alloc(12);
  let bytesRead;
  try {
    ({ bytesRead } = await handle.read(signature, 0, signature.length, 0));
  } finally {
    await handle.close();
  }

  if (
    bytesRead >= 8
    && signature.subarray(0, 8).equals(
      Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    )
  ) return 'image/png';
  if (
    bytesRead >= 3
    && signature[0] === 0xff
    && signature[1] === 0xd8
    && signature[2] === 0xff
  ) return 'image/jpeg';
  if (
    bytesRead >= 12
    && signature.toString('ascii', 0, 4) === 'RIFF'
    && signature.toString('ascii', 8, 12) === 'WEBP'
  ) return 'image/webp';
  return null;
}

async function storeFileChunks(connection, bookId, kind, filePath) {
  let chunkIndex = 0;
  for await (const chunk of createReadStream(filePath, {
    highWaterMark: FILE_CHUNK_SIZE,
  })) {
    await connection.execute(
      `INSERT INTO platform_book_file_chunks
        (book_id, file_kind, chunk_index, file_data)
       VALUES (?, ?, ?, ?)`,
      [bookId, kind, chunkIndex, chunk],
    );
    chunkIndex += 1;
  }
}

async function readFileChunks(pool, bookId, kind) {
  const [chunks] = await pool.execute(
    `SELECT chunk_index, file_data FROM platform_book_file_chunks
     WHERE book_id = ? AND file_kind = ? ORDER BY chunk_index`,
    [bookId, kind],
  );
  if (chunks.length === 0) {
    throw new HttpError(404, 'FILE_NOT_FOUND', 'Le fichier de ce livre est indisponible.');
  }
  return Buffer.concat(chunks.map((chunk) => chunk.file_data));
}

async function deliverStoredFile(pool, response, bookId, kind, contentType, fileName) {
  const contents = await readFileChunks(pool, bookId, kind);
  response.set({
    'Content-Type': contentType,
    'Content-Length': String(contents.length),
    'Content-Disposition': `attachment; filename="${path.basename(fileName).replace(/["\\\r\n]/g, '_')}"`,
    'X-Content-Type-Options': 'nosniff',
  });
  response.end(contents);
}

async function sendPasswordResetEmail({
  apiKey,
  fromEmail,
  fromName,
  toEmail,
  resetUrl,
}) {
  const response = await fetch('https://api.brevo.com/v3/smtp/email', {
    method: 'POST',
    headers: {
      accept: 'application/json',
      'api-key': apiKey,
      'content-type': 'application/json',
    },
    body: JSON.stringify({
      sender: { email: fromEmail, name: fromName },
      to: [{ email: toEmail }],
      subject: 'Réinitialisation de votre mot de passe',
      textContent: `Pour choisir un nouveau mot de passe, ouvrez ce lien (valable 30 minutes) : ${resetUrl}`,
      htmlContent: `<p>Vous avez demandé à réinitialiser votre mot de passe.</p><p><a href="${resetUrl}">Choisir un nouveau mot de passe</a></p><p>Ce lien expire dans 30 minutes. Si vous n’êtes pas à l’origine de cette demande, ignorez cet e-mail.</p>`,
    }),
  });
  if (!response.ok) {
    throw new Error(`Le service d’e-mail a répondu avec le statut ${response.status}.`);
  }
}

export function createApiRouter({
  pool,
  jwtSecret,
  privateFilesDirectory,
  saspay = null,
  saspayEnvironment = 'sandbox',
  mailApiKey = '',
  mailFromEmail = '',
  mailFromName = 'Application Livre',
  publicApiUrl = '',
}) {
  const router = express.Router();
  const auth = authenticate(pool, jwtSecret);
  const stagingDirectory = path.join(privateFilesDirectory, '.incoming');
  const upload = createUploadMiddleware(stagingDirectory);
  const paymentLimiter = rateLimit({
    windowMs: 15 * 60 * 1000,
    limit: 20,
    standardHeaders: 'draft-8',
    legacyHeaders: false,
  });

  router.get('/payments/return', (request, response) => {
    const orderId = z.coerce.number().int().positive().safeParse(
      request.query.orderId,
    );
    if (!orderId.success) {
      throw new HttpError(
        400,
        'INVALID_PAYMENT_RETURN',
        'Le numéro de commande du retour de paiement est invalide.',
      );
    }

    response.redirect(
      303,
      `ebookpro://payment-return?orderId=${orderId.data}`,
    );
  });

  router.get('/health/live', (_request, response) => {
    response.json({ status: 'ok' });
  });

  router.get('/health/ready', async (_request, response) => {
    await pool.execute('SELECT 1');
    response.json({ status: 'ready' });
  });

  const authLimiter = rateLimit({
    windowMs: 15 * 60 * 1000,
    limit: 10,
    standardHeaders: 'draft-8',
    legacyHeaders: false,
    message: {
      error: 'RATE_LIMITED',
      message: 'Trop de tentatives. Réessayez plus tard.',
    },
  });
  const passwordResetLimiter = rateLimit({
    windowMs: 15 * 60 * 1000,
    limit: 5,
    standardHeaders: 'draft-8',
    legacyHeaders: false,
  });
  const uploadLimiter = rateLimit({
    windowMs: 60 * 60 * 1000,
    limit: 10,
    standardHeaders: 'draft-8',
    legacyHeaders: false,
    message: {
      error: 'RATE_LIMITED',
      message: 'Trop de dépôts. Réessayez plus tard.',
    },
  });

  router.post('/auth/forgot-password', passwordResetLimiter, async (request, response) => {
    if (!mailApiKey || !mailFromEmail || !publicApiUrl) {
      throw new HttpError(
        503,
        'PASSWORD_RESET_NOT_CONFIGURED',
        'La récupération par e-mail n’est pas encore configurée.',
      );
    }

    const { email } = resetRequestSchema.parse(request.body);
    const [users] = await pool.execute(
      'SELECT id FROM platform_users WHERE email = ? LIMIT 1',
      [email],
    );
    if (users[0]) {
      const token = randomBytes(32).toString('hex');
      const tokenHash = createHash('sha256').update(token).digest('hex');
      await pool.execute(
        'DELETE FROM platform_password_reset_tokens WHERE user_id = ?',
        [users[0].id],
      );
      await pool.execute(
        `INSERT INTO platform_password_reset_tokens (token_hash, user_id, expires_at)
         VALUES (?, ?, DATE_ADD(UTC_TIMESTAMP(), INTERVAL 30 MINUTE))`,
        [tokenHash, users[0].id],
      );
      const resetUrl = `${publicApiUrl.replace(/\/+$/, '')}/api/auth/reset-password?token=${token}`;
      try {
        await sendPasswordResetEmail({
          apiKey: mailApiKey,
          fromEmail: mailFromEmail,
          fromName: mailFromName,
          toEmail: email,
          resetUrl,
        });
      } catch (error) {
        await pool.execute(
          'DELETE FROM platform_password_reset_tokens WHERE token_hash = ?',
          [tokenHash],
        );
        console.error(`Échec d’envoi de l’e-mail de réinitialisation : ${error.message}`);
        throw new HttpError(
          502,
          'PASSWORD_RESET_EMAIL_FAILED',
          'L’e-mail n’a pas pu être envoyé. Réessayez plus tard.',
        );
      }
    }

    response.json({
      message: 'Si cette adresse possède un compte, un lien de réinitialisation a été envoyé.',
    });
  });

  router.get('/auth/reset-password', (request, response) => {
    const token = typeof request.query.token === 'string'
      && /^[a-f0-9]{64}$/.test(request.query.token)
      ? request.query.token
      : '';
    response.type('html').send(`<!doctype html>
      <html lang="fr"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
      <title>Nouveau mot de passe</title>
      <h1>Choisir un nouveau mot de passe</h1>
      ${token
        ? `<form method="post" action="/api/auth/reset-password">
          <input type="hidden" name="token" value="${token}">
          <label>Nouveau mot de passe (8 caractères minimum)
            <input type="password" name="password" minlength="8" maxlength="128" required autocomplete="new-password">
          </label>
          <button type="submit">Enregistrer le mot de passe</button>
        </form>`
        : '<p>Ce lien est invalide. Demandez une nouvelle réinitialisation depuis l’application.</p>'}
      </html>`);
  });

  router.post('/auth/reset-password', async (request, response) => {
    const input = resetPasswordSchema.parse(request.body);
    const tokenHash = createHash('sha256').update(input.token).digest('hex');
    const connection = await pool.getConnection();
    try {
      await connection.beginTransaction();
      const [tokens] = await connection.execute(
        `SELECT user_id FROM platform_password_reset_tokens
         WHERE token_hash = ? AND consumed_at IS NULL
           AND expires_at > UTC_TIMESTAMP()
         LIMIT 1 FOR UPDATE`,
        [tokenHash],
      );
      if (!tokens[0]) {
        throw new HttpError(
          400,
          'PASSWORD_RESET_INVALID',
          'Ce lien a expiré ou a déjà été utilisé. Demandez-en un nouveau.',
        );
      }

      const passwordHash = await bcrypt.hash(input.password, 12);
      await connection.execute(
        'UPDATE platform_users SET password_hash = ? WHERE id = ?',
        [passwordHash, tokens[0].user_id],
      );
      await connection.execute(
        'UPDATE platform_password_reset_tokens SET consumed_at = UTC_TIMESTAMP() WHERE token_hash = ?',
        [tokenHash],
      );
      await connection.execute(
        'DELETE FROM platform_password_reset_tokens WHERE user_id = ? AND token_hash <> ?',
        [tokens[0].user_id, tokenHash],
      );
      await connection.commit();
    } catch (error) {
      await connection.rollback();
      throw error;
    } finally {
      connection.release();
    }

    if (request.is('application/json')) {
      response.json({ message: 'Mot de passe modifié. Vous pouvez vous connecter.' });
    } else {
      response.type('html').send(
        '<!doctype html><html lang="fr"><meta charset="utf-8"><title>Mot de passe modifié</title><h1>Mot de passe modifié</h1><p>Retournez dans l’application et connectez-vous avec votre nouveau mot de passe.</p></html>',
      );
    }
  });

  router.post('/auth/register', authLimiter, async (request, response) => {
    const input = registerSchema.parse(request.body);
    const passwordHash = await bcrypt.hash(input.password, 12);
    const status = input.accountType === 'author' ? 'pending' : 'active';

    try {
      const [result] = await pool.execute(
        `INSERT INTO platform_users
          (email, password_hash, display_name, role, status)
         VALUES (?, ?, ?, ?, ?)`,
        [input.email, passwordHash, input.displayName, input.accountType, status],
      );
      response.status(201).json({
        user: publicUser({
          id: result.insertId,
          email: input.email,
          display_name: input.displayName,
          role: input.accountType,
          status,
        }),
        message: status === 'pending'
          ? 'Votre demande de compte auteur est en attente de validation.'
          : 'Votre compte lecteur est créé.',
      });
    } catch (error) {
      if (error.code === 'ER_DUP_ENTRY') {
        throw new HttpError(409, 'EMAIL_ALREADY_USED', 'Cette adresse e-mail est déjà utilisée.');
      }
      throw error;
    }
  });

  router.post('/auth/login', authLimiter, async (request, response) => {
    const input = loginSchema.parse(request.body);
    const [users] = await pool.execute(
      `SELECT id, email, password_hash, display_name, role, status
       FROM platform_users WHERE email = ? LIMIT 1`,
      [input.email],
    );
    const user = users[0];
    const passwordMatches = user
      ? await bcrypt.compare(input.password, user.password_hash)
      : false;
    if (!user || !passwordMatches) {
      throw new HttpError(401, 'INVALID_CREDENTIALS', 'E-mail ou mot de passe invalide.');
    }
    if (user.status === 'pending') {
      throw new HttpError(403, 'ACCOUNT_PENDING', 'Votre compte attend la validation de l’administrateur.');
    }
    if (user.status !== 'active') {
      throw new HttpError(403, 'ACCOUNT_SUSPENDED', 'Ce compte est suspendu.');
    }

    response.json({
      token: signAccessToken(user.id, jwtSecret),
      user: publicUser(user),
    });
  });

  router.get('/auth/me', auth, (request, response) => {
    response.json({ user: publicUser(request.user) });
  });

  router.patch('/auth/profile', auth, async (request, response) => {
    const input = profileSchema.parse(request.body);
    const [users] = await pool.execute(
      'SELECT id, email, password_hash, display_name, role, status FROM platform_users WHERE id = ? LIMIT 1',
      [request.user.id],
    );
    const user = users[0];
    if (!user || !(await bcrypt.compare(input.currentPassword, user.password_hash))) {
      throw new HttpError(401, 'CURRENT_PASSWORD_INVALID', 'Le mot de passe actuel est incorrect.');
    }

    const fields = [];
    const values = [];
    if (input.email !== undefined && input.email !== user.email) {
      fields.push('email = ?');
      values.push(input.email);
      user.email = input.email;
    }
    if (input.newPassword !== undefined) {
      fields.push('password_hash = ?');
      values.push(await bcrypt.hash(input.newPassword, 12));
    }
    if (fields.length === 0) {
      response.json({ user: publicUser(user), message: 'Aucune modification.' });
      return;
    }

    try {
      await pool.execute(
        `UPDATE platform_users SET ${fields.join(', ')} WHERE id = ?`,
        [...values, request.user.id],
      );
    } catch (error) {
      if (error.code === 'ER_DUP_ENTRY') {
        throw new HttpError(409, 'EMAIL_ALREADY_USED', 'Cette adresse e-mail est déjà utilisée.');
      }
      throw error;
    }
    if (input.newPassword !== undefined) {
      await pool.execute(
        'DELETE FROM platform_password_reset_tokens WHERE user_id = ?',
        [request.user.id],
      );
    }
    response.json({ user: publicUser(user), message: 'Profil mis à jour.' });
  });

  router.get('/categories', async (_request, response) => {
    const [categories] = await pool.execute(
      `SELECT id, name
       FROM platform_categories
       WHERE is_active = 1
       ORDER BY id`,
    );
    response.json({ categories });
  });

  router.get('/favorites', auth, requireRole('reader', 'author'), async (request, response) => {
    const [books] = await pool.execute(
      `SELECT b.id, b.title, b.description, b.price_amount, b.currency,
              b.file_type, b.cover_mime_type, b.category_id,
              c.name AS category_name, u.display_name AS author_name,
              COALESCE(ratings.average_rating, 0) AS average_rating,
              COALESCE(ratings.review_count, 0) AS review_count
       FROM platform_book_favorites f
       JOIN platform_books b ON b.id = f.book_id AND b.status = 'approved'
       JOIN platform_users u ON u.id = b.author_id
       LEFT JOIN platform_categories c ON c.id = b.category_id
       LEFT JOIN (
         SELECT book_id, AVG(rating) AS average_rating, COUNT(*) AS review_count
         FROM platform_book_reviews GROUP BY book_id
       ) ratings ON ratings.book_id = b.id
       WHERE f.user_id = ?
       ORDER BY f.created_at DESC`,
      [request.user.id],
    );
    response.json({ books });
  });

  router.post(
    '/favorites/:id',
    auth,
    requireRole('reader', 'author'),
    async (request, response) => {
      const bookId = z.coerce.number().int().positive().parse(request.params.id);
      const [books] = await pool.execute(
        `SELECT id FROM platform_books
         WHERE id = ? AND status = 'approved' LIMIT 1`,
        [bookId],
      );
      if (books.length === 0) {
        throw new HttpError(404, 'BOOK_NOT_FOUND', 'Ce livre n’est pas disponible.');
      }
      await pool.execute(
        `INSERT INTO platform_book_favorites (user_id, book_id)
         VALUES (?, ?) ON DUPLICATE KEY UPDATE book_id = VALUES(book_id)`,
        [request.user.id, bookId],
      );
      response.json({ isFavorite: true });
    },
  );

  router.delete(
    '/favorites/:id',
    auth,
    requireRole('reader', 'author'),
    async (request, response) => {
      const bookId = z.coerce.number().int().positive().parse(request.params.id);
      await pool.execute(
        `DELETE FROM platform_book_favorites
         WHERE user_id = ? AND book_id = ?`,
        [request.user.id, bookId],
      );
      response.json({ isFavorite: false });
    },
  );

  router.get(
    '/books/:id/reviews',
    auth,
    requireRole('reader', 'author'),
    async (request, response) => {
      const bookId = z.coerce.number().int().positive().parse(request.params.id);
      const [books] = await pool.execute(
        `SELECT id FROM platform_books
         WHERE id = ? AND status = 'approved' LIMIT 1`,
        [bookId],
      );
      if (books.length === 0) {
        throw new HttpError(404, 'BOOK_NOT_FOUND', 'Ce livre n’est pas disponible.');
      }
      const [[reviews], [purchases], [myReviews]] = await Promise.all([
        pool.execute(
          `SELECT r.rating, r.review_text, r.created_at,
                  u.display_name AS reviewer_name
           FROM platform_book_reviews r
           JOIN platform_users u ON u.id = r.user_id
           WHERE r.book_id = ? ORDER BY r.created_at DESC LIMIT 50`,
          [bookId],
        ),
        pool.execute(
          `SELECT id FROM platform_orders
           WHERE buyer_id = ? AND book_id = ? AND status = 'paid'
           LIMIT 1`,
          [request.user.id, bookId],
        ),
        pool.execute(
          `SELECT rating, review_text
           FROM platform_book_reviews WHERE user_id = ? AND book_id = ? LIMIT 1`,
          [request.user.id, bookId],
        ),
      ]);
      response.json({
        reviews,
        canReview: purchases.length > 0,
        myReview: myReviews[0] ?? null,
      });
    },
  );

  router.put(
    '/books/:id/reviews',
    auth,
    requireRole('reader', 'author'),
    async (request, response) => {
      const bookId = z.coerce.number().int().positive().parse(request.params.id);
      const input = readerBookReviewSchema.parse(request.body);
      const [books] = await pool.execute(
        `SELECT id, title, author_id
         FROM platform_books WHERE id = ? AND status = 'approved' LIMIT 1`,
        [bookId],
      );
      const book = books[0];
      if (!book) {
        throw new HttpError(404, 'BOOK_NOT_FOUND', 'Ce livre n’est pas disponible.');
      }
      const [purchases] = await pool.execute(
        `SELECT id FROM platform_orders
         WHERE buyer_id = ? AND book_id = ? AND status = 'paid' LIMIT 1`,
        [request.user.id, bookId],
      );
      if (purchases.length === 0) {
        throw new HttpError(
          403,
          'PURCHASE_REQUIRED',
          'Achetez ce livre avant de publier un avis.',
        );
      }
      await pool.execute(
        `INSERT INTO platform_book_reviews
           (user_id, book_id, rating, review_text)
         VALUES (?, ?, ?, ?)
         ON DUPLICATE KEY UPDATE
           rating = VALUES(rating), review_text = VALUES(review_text)`,
        [request.user.id, bookId, input.rating, input.reviewText || null],
      );
      if (String(book.author_id) !== String(request.user.id)) {
        await insertNotification(pool, {
          userId: book.author_id,
          eventKey: `review-${bookId}-${request.user.id}`,
          type: 'review',
          title: 'Nouvel avis sur votre livre',
          message: `Un lecteur a évalué « ${book.title} » à ${input.rating}/5.`,
          bookId,
        });
      }
      response.json({
        review: {
          rating: input.rating,
          reviewText: input.reviewText || null,
        },
        message: 'Votre avis a été enregistré.',
      });
    },
  );

  router.get('/notifications', auth, async (request, response) => {
    const [[notifications], [counts]] = await Promise.all([
      pool.execute(
        `SELECT id, notification_type, title, message, book_id, read_at, created_at
         FROM platform_notifications
         WHERE user_id = ? ORDER BY created_at DESC LIMIT 50`,
        [request.user.id],
      ),
      pool.execute(
        `SELECT COUNT(*) AS unread_count
         FROM platform_notifications
         WHERE user_id = ? AND read_at IS NULL`,
        [request.user.id],
      ),
    ]);
    response.json({
      notifications,
      unreadCount: Number(counts[0].unread_count),
    });
  });

  router.patch('/notifications/read-all', auth, async (request, response) => {
    await pool.execute(
      `UPDATE platform_notifications SET read_at = CURRENT_TIMESTAMP
       WHERE user_id = ? AND read_at IS NULL`,
      [request.user.id],
    );
    response.json({ message: 'Notifications marquées comme lues.' });
  });

  router.patch('/notifications/:id/read', auth, async (request, response) => {
    const id = z.coerce.number().int().positive().parse(request.params.id);
    const [result] = await pool.execute(
      `UPDATE platform_notifications SET read_at = CURRENT_TIMESTAMP
       WHERE id = ? AND user_id = ? AND read_at IS NULL`,
      [id, request.user.id],
    );
    if (result.affectedRows === 0) {
      const [notifications] = await pool.execute(
        `SELECT id FROM platform_notifications WHERE id = ? AND user_id = ?`,
        [id, request.user.id],
      );
      if (notifications.length === 0) {
        throw new HttpError(404, 'NOTIFICATION_NOT_FOUND', 'Notification introuvable.');
      }
    }
    response.json({ message: 'Notification marquée comme lue.' });
  });

  router.get(
    '/reader/progress/:bookId',
    auth,
    requireRole('reader', 'author'),
    async (request, response) => {
      const bookId = z.coerce.number().int().positive().parse(request.params.bookId);
      const [purchases] = await pool.execute(
        `SELECT id FROM platform_orders
         WHERE buyer_id = ? AND book_id = ? AND status = 'paid' LIMIT 1`,
        [request.user.id, bookId],
      );
      if (purchases.length === 0) {
        throw new HttpError(403, 'PURCHASE_REQUIRED', 'Livre acheté requis.');
      }
      const [progress] = await pool.execute(
        `SELECT pdf_page, docx_offset, docx_paragraph, updated_at
         FROM platform_reader_progress
         WHERE user_id = ? AND book_id = ? LIMIT 1`,
        [request.user.id, bookId],
      );
      response.json({ progress: progress[0] ?? null });
    },
  );

  router.put(
    '/reader/progress/:bookId',
    auth,
    requireRole('reader', 'author'),
    async (request, response) => {
      const bookId = z.coerce.number().int().positive().parse(request.params.bookId);
      const input = readerProgressSchema.parse(request.body);
      const [purchases] = await pool.execute(
        `SELECT id FROM platform_orders
         WHERE buyer_id = ? AND book_id = ? AND status = 'paid' LIMIT 1`,
        [request.user.id, bookId],
      );
      if (purchases.length === 0) {
        throw new HttpError(403, 'PURCHASE_REQUIRED', 'Livre acheté requis.');
      }
      await pool.execute(
        `INSERT INTO platform_reader_progress
           (user_id, book_id, pdf_page, docx_offset, docx_paragraph)
         VALUES (?, ?, ?, ?, ?)
         ON DUPLICATE KEY UPDATE
           pdf_page = VALUES(pdf_page),
           docx_offset = VALUES(docx_offset),
           docx_paragraph = VALUES(docx_paragraph)`,
        [
          request.user.id,
          bookId,
          input.pdfPage,
          input.docxOffset,
          input.docxParagraph,
        ],
      );
      response.json({ message: 'Progression enregistrée.' });
    },
  );

  router.get('/books', async (request, response) => {
    const {
      page,
      limit,
      search,
      offset,
      categoryId,
      fileType,
      minPrice,
      maxPrice,
      sort,
    } = parsePage(request.query);
    const searchTerm = `%${search}%`;
    const conditions = [
      "b.status = 'approved'",
      '(? = \'\' OR b.title LIKE ? OR u.display_name LIKE ?)',
    ];
    const parameters = [search, searchTerm, searchTerm];
    if (categoryId !== undefined) {
      conditions.push('b.category_id = ?');
      parameters.push(categoryId);
    }
    if (fileType !== undefined) {
      conditions.push('b.file_type = ?');
      parameters.push(fileType);
    }
    if (minPrice !== undefined) {
      conditions.push('b.price_amount >= ?');
      parameters.push(minPrice);
    }
    if (maxPrice !== undefined) {
      conditions.push('b.price_amount <= ?');
      parameters.push(maxPrice);
    }
    const where = conditions.join(' AND ');
    const orderBy =
      sort === 'best_sellers'
        ? 'sales.sales_count DESC, b.created_at DESC'
        : 'b.created_at DESC';
    const [rows, countRows] = await Promise.all([
      pool.execute(
        `SELECT b.id, b.title, b.description, b.price_amount, b.currency,
                b.file_type, b.cover_mime_type, b.created_at, b.category_id,
                c.name AS category_name, COALESCE(sales.sales_count, 0) AS sales_count,
                COALESCE(ratings.average_rating, 0) AS average_rating,
                COALESCE(ratings.review_count, 0) AS review_count,
                u.display_name AS author_name
         FROM platform_books b
         JOIN platform_users u ON u.id = b.author_id
         LEFT JOIN platform_categories c ON c.id = b.category_id
         LEFT JOIN (
           SELECT book_id, COUNT(*) AS sales_count
           FROM platform_orders WHERE status = 'paid'
           GROUP BY book_id
         ) sales ON sales.book_id = b.id
         LEFT JOIN (
           SELECT book_id, AVG(rating) AS average_rating, COUNT(*) AS review_count
           FROM platform_book_reviews GROUP BY book_id
         ) ratings ON ratings.book_id = b.id
         WHERE ${where}
         ORDER BY ${orderBy}
         LIMIT ${limit} OFFSET ${offset}`,
        parameters,
      ),
      pool.execute(
        `SELECT COUNT(*) AS total
         FROM platform_books b
         JOIN platform_users u ON u.id = b.author_id
         WHERE ${where}`,
        parameters,
      ),
    ]);

    response.json({
      books: rows[0],
      page,
      limit,
      total: Number(countRows[0][0].total),
    });
  });

  router.get('/books/:id/cover', async (request, response) => {
    const id = z.coerce.number().int().positive().parse(request.params.id);
    const [books] = await pool.execute(
      `SELECT cover_mime_type FROM platform_books
       WHERE id = ? AND status = 'approved' LIMIT 1`,
      [id],
    );
    const book = books[0];
    if (!book?.cover_mime_type) {
      throw new HttpError(404, 'COVER_NOT_FOUND', 'La couverture de ce livre est indisponible.');
    }
    const contents = await readFileChunks(pool, id, 'cover');
    response.set({
      'Content-Type': book.cover_mime_type,
      'Content-Length': String(contents.length),
      'Cache-Control': 'public, max-age=300',
      'Cross-Origin-Resource-Policy': 'cross-origin',
      'X-Content-Type-Options': 'nosniff',
    });
    response.end(contents);
  });

  router.post(
      '/payments/checkout',
      auth,
      requireRole('reader', 'author'),
      paymentLimiter,
      async (request, response) => {
        const { bookId } = z.object({
          bookId: z.coerce.number().int().positive(),
        }).parse(request.body);

        const [existingOrders] = await pool.execute(
          `SELECT id, status, provider_reference, amount, currency, payment_provider
           FROM platform_orders
           WHERE buyer_id = ? AND book_id = ?
             AND status IN ('paid', 'pending_payment')
           ORDER BY id DESC LIMIT 1`,
          [request.user.id, bookId],
        );
        if (existingOrders[0]?.status === 'paid') {
          await notifyPurchase(pool, {
            orderId: existingOrders[0].id,
            buyerId: request.user.id,
            bookId,
          });
          response.json({
            orderId: existingOrders[0].id,
            alreadyPaid: true,
          });
          return;
        }
        if (
          existingOrders[0]?.status === 'pending_payment'
          && existingOrders[0].payment_provider !== 'SasPay'
        ) {
          await pool.execute(
            `UPDATE platform_orders SET status = 'failed'
             WHERE id = ? AND buyer_id = ? AND status = 'pending_payment'`,
            [existingOrders[0].id, request.user.id],
          );
        } else if (existingOrders[0]?.status === 'pending_payment') {
          if (!saspay || !existingOrders[0].provider_reference) {
            throw new HttpError(
              503,
              'PAYMENT_NOT_CONFIGURED',
              'La commande existe déjà, mais son lien SasPay ne peut pas être récupéré.',
            );
          }
          try {
            const sessionStatus = await saspay.getCheckoutStatus(
              existingOrders[0].provider_reference,
            );
            if (sessionStatus.status === 'PAID') {
              const paymentId = sessionStatus.transaction_id;
              if (typeof paymentId !== 'string' || paymentId.length === 0) {
                throw new HttpError(
                  502,
                  'PAYMENT_VERIFICATION_FAILED',
                  'SasPay n’a pas retourné la transaction associée au paiement.',
                );
              }
              const payment = await saspay.verifyPayment(paymentId);
              if (
                payment.status !== 'SUCCESS'
                || !matchesSasPayPayment(
                  payment,
                  existingOrders[0],
                  paymentId,
                )
              ) {
                throw new HttpError(
                  409,
                  'PAYMENT_DETAILS_MISMATCH',
                  'Les détails du paiement SasPay ne correspondent pas à cette commande.',
                );
              }
              await pool.execute(
                `UPDATE platform_orders
                 SET status = 'paid', paid_at = CURRENT_TIMESTAMP
                 WHERE id = ? AND buyer_id = ? AND status = 'pending_payment'`,
                [existingOrders[0].id, request.user.id],
              );
              await notifyPurchase(pool, {
                orderId: existingOrders[0].id,
                buyerId: request.user.id,
                bookId,
              });
              response.json({
                orderId: existingOrders[0].id,
                alreadyPaid: true,
              });
              return;
            }
            if (['EXPIRED', 'CANCELLED'].includes(sessionStatus.status)) {
              await pool.execute(
                `UPDATE platform_orders SET status = 'failed'
                 WHERE id = ? AND buyer_id = ? AND status = 'pending_payment'`,
                [existingOrders[0].id, request.user.id],
              );
            } else {
              const session = await saspay.getCheckoutSession(
                existingOrders[0].provider_reference,
              );
              response.json({
                orderId: existingOrders[0].id,
                alreadyPaid: false,
                paymentUrl: session.checkout_url,
                currency: 'XOF',
                environment: saspayEnvironment,
              });
              return;
            }
          } catch (error) {
            if (error instanceof HttpError) throw error;
            console.error(`Échec de récupération du paiement SasPay : ${error.message}`);
            throw new HttpError(
              502,
              'PAYMENT_PROVIDER_ERROR',
              'SasPay n’a pas pu vérifier ou réouvrir le paiement. Réessayez plus tard.',
            );
          }
        }

        if (!saspay) {
          throw new HttpError(
            503,
            'PAYMENT_NOT_CONFIGURED',
            'Le paiement SasPay n’est pas encore configuré sur le serveur.',
          );
        }

        const [books] = await pool.execute(
          `SELECT b.id, b.title, b.price_amount, b.currency,
                  b.author_id, u.display_name AS author_name
           FROM platform_books b
           JOIN platform_users u ON u.id = b.author_id
           WHERE b.id = ? AND b.status = 'approved'
           LIMIT 1`,
          [bookId],
        );
        const book = books[0];
        if (!book) {
          throw new HttpError(404, 'BOOK_NOT_FOUND', 'Ce livre n’est pas disponible.');
        }
        if (String(book.author_id) === String(request.user.id)) {
          throw new HttpError(403, 'OWN_BOOK', 'Vous ne pouvez pas acheter votre propre livre.');
        }
        const amount = Number(book.price_amount);
        if (
          book.currency !== 'XOF'
          || !Number.isSafeInteger(amount)
          || amount < 1
        ) {
          throw new HttpError(
            400,
            'UNSUPPORTED_BOOK_PRICE',
            'Le paiement SasPay nécessite un prix entier en XOF supérieur à zéro.',
          );
        }

        const [settings] = await pool.execute(
          `SELECT setting_value FROM platform_settings
           WHERE setting_key = 'commission_percent' LIMIT 1`,
        );
        const commissionPercent = settings[0]?.setting_value == null
          ? 0
          : Number(settings[0].setting_value);
        if (!Number.isFinite(commissionPercent)) {
          throw new HttpError(
            500,
            'INVALID_COMMISSION',
            'La commission configurée est invalide.',
          );
        }
        const platformFee = Math.round(amount * commissionPercent / 100);
        const sellerPayout = amount - platformFee;

        const [insertResult] = await pool.execute(
          `INSERT INTO platform_orders
            (buyer_id, book_id, amount, platform_fee, seller_payout,
             commission_percent, currency, payment_provider, status)
            VALUES (?, ?, ?, ?, ?, ?, 'XOF', 'SasPay', 'pending_payment')`,
          [
            request.user.id,
            bookId,
            amount,
            platformFee,
            sellerPayout,
            commissionPercent.toFixed(2),
          ],
        );
        const orderId = insertResult.insertId;
        let checkout;
        try {
          const returnUrl = publicApiUrl
            ? new URL('/api/payments/return', publicApiUrl)
            : null;
          returnUrl?.searchParams.set('orderId', String(orderId));
          checkout = await saspay.createCheckout({
            orderId,
            amount,
            currency: 'XOF',
            description: `Achat du livre : ${book.title}`,
            ...(returnUrl ? { returnUrl: returnUrl.toString() } : {}),
            customer: {
              email: request.user.email,
              name: request.user.display_name,
            },
          });
        } catch (error) {
          await pool.execute(
            `UPDATE platform_orders SET status = 'failed'
             WHERE id = ? AND status = 'pending_payment'`,
            [orderId],
          );
          console.error(`Échec de création du paiement SasPay : ${error.message}`);
          throw new HttpError(
            502,
            'PAYMENT_PROVIDER_ERROR',
            'SasPay n’a pas pu créer le paiement. Réessayez plus tard.',
          );
        }

        await pool.execute(
          `UPDATE platform_orders
           SET provider_reference = ?
           WHERE id = ? AND status = 'pending_payment'`,
          [checkout.sessionId, orderId],
        );
        response.status(201).json({
          orderId,
          alreadyPaid: false,
          paymentUrl: checkout.paymentUrl,
          amount,
          currency: 'XOF',
          environment: saspayEnvironment,
        });
      },
  );

  router.get(
      '/payments/orders/:id',
      auth,
      requireRole('reader', 'author'),
      paymentLimiter,
      async (request, response) => {
        const id = z.coerce.number().int().positive().parse(request.params.id);
        const [orders] = await pool.execute(
          `SELECT id, book_id, amount, currency, status, provider_reference
           FROM platform_orders WHERE id = ? AND buyer_id = ? LIMIT 1`,
          [id, request.user.id],
        );
        const order = orders[0];
        if (!order) {
          throw new HttpError(404, 'ORDER_NOT_FOUND', 'Commande introuvable.');
        }
        if (order.status === 'paid') {
          await notifyPurchase(pool, {
            orderId: order.id,
            buyerId: request.user.id,
            bookId: order.book_id,
          });
          response.json({ orderId: order.id, bookId: order.book_id, paid: true });
          return;
        }
        if (order.status !== 'pending_payment' || !order.provider_reference) {
          response.json({ orderId: order.id, bookId: order.book_id, paid: false });
          return;
        }
        if (!saspay) {
          throw new HttpError(
            503,
            'PAYMENT_NOT_CONFIGURED',
            'La vérification SasPay n’est pas configurée sur le serveur.',
          );
        }

        let sessionStatus;
        try {
          sessionStatus = await saspay.getCheckoutStatus(order.provider_reference);
        } catch (error) {
          console.error(`Échec de vérification du paiement SasPay : ${error.message}`);
          throw new HttpError(
            502,
            'PAYMENT_VERIFICATION_FAILED',
            'Impossible de vérifier le paiement auprès de SasPay.',
          );
        }

        let payment = null;
        if (sessionStatus.status === 'PAID') {
          if (
            typeof sessionStatus.transaction_id !== 'string'
            || sessionStatus.transaction_id.length === 0
          ) {
            throw new HttpError(
              502,
              'PAYMENT_VERIFICATION_FAILED',
              'SasPay n’a pas retourné la transaction associée au paiement.',
            );
          }
          try {
            payment = await saspay.verifyPayment(sessionStatus.transaction_id);
          } catch (error) {
            console.error(`Échec de vérification de la transaction SasPay : ${error.message}`);
            throw new HttpError(
              502,
              'PAYMENT_VERIFICATION_FAILED',
              'Impossible de vérifier la transaction auprès de SasPay.',
            );
          }
        }

        if (
          payment?.status === 'SUCCESS'
          && matchesSasPayPayment(
            payment,
            order,
            sessionStatus.transaction_id,
          )
        ) {
          await pool.execute(
            `UPDATE platform_orders
             SET status = 'paid', paid_at = CURRENT_TIMESTAMP
             WHERE id = ? AND buyer_id = ? AND status = 'pending_payment'`,
            [id, request.user.id],
          );
          await notifyPurchase(pool, {
            orderId: id,
            buyerId: request.user.id,
            bookId: order.book_id,
          });
          const [updatedOrders] = await pool.execute(
            `SELECT id, book_id, status FROM platform_orders
             WHERE id = ? AND buyer_id = ? LIMIT 1`,
            [id, request.user.id],
          );
          response.json({
            orderId: updatedOrders[0].id,
            bookId: updatedOrders[0].book_id,
            paid: updatedOrders[0].status === 'paid',
          });
          return;
        }
        if (['EXPIRED', 'CANCELLED'].includes(sessionStatus.status)) {
          await pool.execute(
            `UPDATE platform_orders SET status = 'failed'
             WHERE id = ? AND buyer_id = ? AND status = 'pending_payment'`,
            [id, request.user.id],
          );
        }
        response.json({ orderId: order.id, bookId: order.book_id, paid: false });
      },
  );

  router.get(
      '/purchases',
      auth,
      requireRole('reader', 'author'),
      async (request, response) => {
        const [books] = await pool.execute(
          `SELECT b.id, b.title, b.description, b.price_amount, b.currency,
                  b.file_type, b.cover_mime_type, u.display_name AS author_name,
                  MAX(o.paid_at) AS purchased_at
           FROM platform_orders o
           JOIN platform_books b ON b.id = o.book_id
           JOIN platform_users u ON u.id = b.author_id
           WHERE o.buyer_id = ? AND o.status = 'paid'
           GROUP BY b.id, b.title, b.description, b.price_amount, b.currency,
                    b.file_type, b.cover_mime_type, u.display_name
           ORDER BY purchased_at DESC`,
          [request.user.id],
        );
        response.json({ books });
      },
  );

  router.get(
      '/purchases/:bookId/file',
      auth,
      requireRole('reader', 'author'),
      async (request, response) => {
        const bookId = z.coerce.number().int().positive().parse(request.params.bookId);
        const [books] = await pool.execute(
          `SELECT b.storage_key, b.file_type, b.original_file_name
           FROM platform_orders o
           JOIN platform_books b ON b.id = o.book_id
           WHERE o.buyer_id = ? AND o.book_id = ? AND o.status = 'paid'
           LIMIT 1`,
          [request.user.id, bookId],
        );
        const book = books[0];
        if (!book) {
          throw new HttpError(
            403,
            'PURCHASE_REQUIRED',
            'Achetez ce livre avant de le télécharger.',
          );
        }

        await deliverStoredFile(
          pool,
          response,
          bookId,
          'document',
          book.file_type === 'pdf'
            ? 'application/pdf'
            : 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
          book.original_file_name,
        );
      },
  );

  router.get('/author/books', auth, requireRole('author'), async (request, response) => {
    const [books] = await pool.execute(
      `SELECT b.id, b.title, b.description, b.price_amount, b.currency,
              b.file_type, b.category_id, c.name AS category_name,
              b.cover_mime_type, b.status, b.review_note, b.created_at, b.reviewed_at
       FROM platform_books b
       LEFT JOIN platform_categories c ON c.id = b.category_id
       WHERE b.author_id = ? ORDER BY b.created_at DESC`,
      [request.user.id],
    );
    response.json({ books });
  });

  router.get('/author/dashboard', auth, requireRole('author'), async (request, response) => {
    const [[bookStats], [salesByCurrency], [topBooks]] = await Promise.all([
      pool.execute(
        `SELECT status, COUNT(*) AS count
         FROM platform_books WHERE author_id = ? GROUP BY status`,
        [request.user.id],
      ),
      pool.execute(
        `SELECT o.currency, COUNT(*) AS paid_orders,
                SUM(o.amount) AS gross_sales,
                SUM(o.platform_fee) AS platform_fees,
                SUM(o.seller_payout) AS author_earnings
         FROM platform_orders o
         JOIN platform_books b ON b.id = o.book_id
         WHERE b.author_id = ? AND o.status = 'paid'
         GROUP BY o.currency ORDER BY o.currency`,
        [request.user.id],
      ),
      pool.execute(
        `SELECT b.id, b.title, COUNT(o.id) AS sales_count,
                COALESCE(SUM(o.seller_payout), 0) AS author_earnings
         FROM platform_books b
         LEFT JOIN platform_orders o
           ON o.book_id = b.id AND o.status = 'paid'
         WHERE b.author_id = ?
         GROUP BY b.id, b.title
         ORDER BY sales_count DESC, b.created_at DESC LIMIT 10`,
        [request.user.id],
      ),
    ]);
    response.json({
      books: bookStats,
      salesByCurrency,
      topBooks,
    });
  });

  router.post(
    '/author/books',
    auth,
    requireRole('author'),
    uploadLimiter,
    (request, response, next) => {
      mkdir(stagingDirectory, { recursive: true }).then(
        () => upload(request, response, next),
        next,
      );
    },
    async (request, response) => {
      const document = request.files?.file?.[0];
      const cover = request.files?.cover?.[0];
      if (!document) {
        if (cover) await removeIfExists(cover.path);
        throw new HttpError(400, 'FILE_REQUIRED', 'Joignez un fichier PDF ou DOCX.');
      }

      try {
        const documentType = await identifyDocument(document.path);
        if (!documentType) {
          throw new HttpError(
            400,
            'UNSUPPORTED_FILE',
            'Le fichier doit être un document PDF ou DOCX valide.',
          );
        }

        if (cover && cover.size > MAX_COVER_SIZE) {
          throw new HttpError(
            413,
            'COVER_TOO_LARGE',
            'La couverture ne doit pas dépasser 5 Mo.',
          );
        }
        const coverMimeType = cover
          ? await identifyCoverImage(cover.path)
          : null;
        if (cover && !coverMimeType) {
          throw new HttpError(
            400,
            'UNSUPPORTED_COVER',
            'La couverture doit être une image JPG, PNG ou WebP valide.',
          );
        }

        const input = bookSchema.parse(request.body);
        const [categories] = await pool.execute(
          `SELECT id, name FROM platform_categories
           WHERE id = ? AND is_active = 1 LIMIT 1`,
          [input.categoryId],
        );
        if (categories.length === 0) {
          throw new HttpError(
            400,
            'INVALID_CATEGORY',
            'Choisissez une catégorie active.',
          );
        }
        const storageKey = randomUUID();
        const connection = await pool.getConnection();
        let result;
        try {
          await connection.beginTransaction();
          [result] = await connection.execute(
            `INSERT INTO platform_books
              (author_id, category_id, title, description, price_amount, currency, storage_key,
               original_file_name, file_type, cover_mime_type, file_size_bytes, status)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'approved')`,
            [
              request.user.id,
              input.categoryId,
              input.title,
              input.description,
              input.price.toFixed(2),
              input.currency,
              storageKey,
              path.basename(document.originalname).replace(/[\\/]/g, '').slice(0, 255),
              documentType,
              coverMimeType,
              document.size,
            ],
          );
          await storeFileChunks(connection, result.insertId, 'document', document.path);
          if (cover) {
            await storeFileChunks(connection, result.insertId, 'cover', cover.path);
          }
          await connection.commit();
        } catch (error) {
          await connection.rollback();
          throw error;
        } finally {
          connection.release();
        }

        response.status(201).json({
          book: {
            id: result.insertId,
            title: input.title,
            categoryId: input.categoryId,
            categoryName: categories[0].name,
            price: input.price.toFixed(2),
            currency: input.currency,
            fileType: documentType,
            status: 'approved',
            coverMimeType,
          },
          message: 'Votre livre est maintenant publié dans le catalogue.',
        });
      } finally {
        await removeIfExists(document.path);
        if (cover) await removeIfExists(cover.path);
      }
    },
  );

  router.get('/admin/users', auth, requireRole('admin'), async (request, response) => {
    const query = z.object({
      status: z.enum(['pending', 'active', 'suspended']).optional(),
      role: z.enum(['reader', 'author', 'admin']).optional(),
    }).parse(request.query);
    const conditions = [];
    const parameters = [];
    if (query.status) {
      conditions.push('status = ?');
      parameters.push(query.status);
    }
    if (query.role) {
      conditions.push('role = ?');
      parameters.push(query.role);
    }

    const where = conditions.length ? `WHERE ${conditions.join(' AND ')}` : '';
    const [users] = await pool.execute(
      `SELECT id, email, display_name, role, status, created_at
       FROM platform_users ${where}
       ORDER BY created_at DESC LIMIT 200`,
      parameters,
    );
    response.json({ users: users.map(publicUser) });
  });

  router.patch(
    '/admin/users/:id/status',
    auth,
    requireRole('admin'),
    async (request, response) => {
      const id = z.coerce.number().int().positive().parse(request.params.id);
      const { status } = userStatusSchema.parse(request.body);
      const [result] = await pool.execute(
        `UPDATE platform_users SET status = ?
         WHERE id = ? AND role <> 'admin'`,
        [status, id],
      );
      if (result.affectedRows === 0) {
        const [users] = await pool.execute(
          "SELECT id FROM platform_users WHERE id = ? AND role <> 'admin' LIMIT 1",
          [id],
        );
        if (users.length > 0) {
          response.json({ message: 'Statut du compte inchangé.' });
          return;
        }
        throw new HttpError(404, 'USER_NOT_FOUND', 'Utilisateur introuvable.');
      }
      if (status === 'active') {
        const [users] = await pool.execute(
          `SELECT id, role FROM platform_users WHERE id = ? LIMIT 1`,
          [id],
        );
        if (users[0]?.role === 'author') {
          await insertNotification(pool, {
            userId: id,
            eventKey: `author-approved-${id}`,
            type: 'account',
            title: 'Compte auteur activé',
            message: 'Votre compte auteur est activé. Vous pouvez déposer vos livres.',
          });
        }
      }
      response.json({ message: 'Statut du compte mis à jour.' });
    },
  );

  router.get(
    '/admin/categories',
    auth,
    requireRole('admin'),
    async (_request, response) => {
      const [categories] = await pool.execute(
        `SELECT id, name, slug, is_active
         FROM platform_categories ORDER BY id`,
      );
      response.json({ categories });
    },
  );

  router.post(
    '/admin/categories',
    auth,
    requireRole('admin'),
    async (request, response) => {
      const { name } = categorySchema.parse(request.body);
      const slug = categorySlug(name);
      if (!slug) {
        throw new HttpError(
          400,
          'INVALID_CATEGORY',
          'Le nom doit contenir au moins une lettre ou un chiffre.',
        );
      }

      let result;
      try {
        [result] = await pool.execute(
          `INSERT INTO platform_categories (name, slug)
           VALUES (?, ?)`,
          [name, slug],
        );
      } catch (error) {
        if (error?.code === 'ER_DUP_ENTRY') {
          throw new HttpError(
            409,
            'CATEGORY_EXISTS',
            'Une catégorie portant ce nom existe déjà.',
          );
        }
        throw error;
      }

      response.status(201).json({
        category: {
          id: result.insertId,
          name,
          slug,
          is_active: 1,
        },
      });
    },
  );

  router.patch(
    '/admin/categories/:id',
    auth,
    requireRole('admin'),
    async (request, response) => {
      const id = z.coerce.number().int().positive().parse(request.params.id);
      const input = categoryUpdateSchema.parse(request.body);
      const updates = [];
      const parameters = [];
      if (input.name !== undefined) {
        const slug = categorySlug(input.name);
        if (!slug) {
          throw new HttpError(
            400,
            'INVALID_CATEGORY',
            'Le nom doit contenir au moins une lettre ou un chiffre.',
          );
        }
        updates.push('name = ?', 'slug = ?');
        parameters.push(input.name, slug);
      }
      if (input.isActive !== undefined) {
        updates.push('is_active = ?');
        parameters.push(input.isActive ? 1 : 0);
      }

      let result;
      try {
        [result] = await pool.execute(
          `UPDATE platform_categories SET ${updates.join(', ')} WHERE id = ?`,
          [...parameters, id],
        );
      } catch (error) {
        if (error?.code === 'ER_DUP_ENTRY') {
          throw new HttpError(
            409,
            'CATEGORY_EXISTS',
            'Une catégorie portant ce nom existe déjà.',
          );
        }
        throw error;
      }

      if (result.affectedRows === 0) {
        const [existing] = await pool.execute(
          'SELECT id FROM platform_categories WHERE id = ? LIMIT 1',
          [id],
        );
        if (existing.length === 0) {
          throw new HttpError(
            404,
            'CATEGORY_NOT_FOUND',
            'Catégorie introuvable.',
          );
        }
      }

      const [categories] = await pool.execute(
        `SELECT id, name, slug, is_active
         FROM platform_categories WHERE id = ? LIMIT 1`,
        [id],
      );
      response.json({ category: categories[0] });
    },
  );

  router.get('/admin/books', auth, requireRole('admin'), async (request, response) => {
    const query = z.object({
      status: z.enum(['pending', 'approved', 'rejected', 'archived']).default('approved'),
    }).parse(request.query);
    const [books] = await pool.execute(
      `SELECT b.id, b.title, b.description, b.price_amount, b.currency,
              b.file_type, b.cover_mime_type, b.original_file_name,
              b.file_size_bytes, b.status, b.category_id,
              c.name AS category_name,
              b.review_note, b.created_at, u.id AS author_id,
              u.email AS author_email, u.display_name AS author_name
       FROM platform_books b
       JOIN platform_users u ON u.id = b.author_id
       LEFT JOIN platform_categories c ON c.id = b.category_id
       WHERE b.status = ? ORDER BY b.created_at ASC LIMIT 200`,
      [query.status],
    );
    response.json({ books });
  });

  router.get(
    '/admin/books/:id/file',
    auth,
    requireRole('admin'),
    async (request, response) => {
      const id = z.coerce.number().int().positive().parse(request.params.id);
      const [books] = await pool.execute(
        `SELECT file_type, original_file_name
         FROM platform_books WHERE id = ? LIMIT 1`,
        [id],
      );
      const book = books[0];
      if (!book) {
        throw new HttpError(404, 'BOOK_NOT_FOUND', 'Livre introuvable.');
      }

      await deliverStoredFile(
        pool,
        response,
        id,
        'document',
        book.file_type === 'pdf'
          ? 'application/pdf'
          : 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        book.original_file_name,
      );
    },
  );

  router.delete('/admin/books/:id', auth, requireRole('admin'), async (request, response) => {
    const id = z.coerce.number().int().positive().parse(request.params.id);
    const [result] = await pool.execute(
      `UPDATE platform_books SET status = 'archived'
       WHERE id = ? AND status <> 'archived'`,
      [id],
    );
    if (result.affectedRows === 0) {
      const [books] = await pool.execute(
        'SELECT id FROM platform_books WHERE id = ? LIMIT 1',
        [id],
      );
      if (books.length === 0) {
        throw new HttpError(404, 'BOOK_NOT_FOUND', 'Livre introuvable.');
      }
    }
    response.json({ message: 'Livre retiré du catalogue.' });
  });

  router.patch(
    '/admin/books/:id/review',
    auth,
    requireRole('admin'),
    async (request, response) => {
      const id = z.coerce.number().int().positive().parse(request.params.id);
      const review = reviewSchema.parse(request.body);
      const [result] = await pool.execute(
        `UPDATE platform_books
         SET status = ?, review_note = ?, reviewed_by = ?, reviewed_at = CURRENT_TIMESTAMP
         WHERE id = ? AND status = 'pending'`,
        [review.status, review.reviewNote || null, request.user.id, id],
      );
      if (result.affectedRows === 0) {
        const [books] = await pool.execute(
          'SELECT id FROM platform_books WHERE id = ? LIMIT 1',
          [id],
        );
        if (books.length === 0) {
          throw new HttpError(404, 'BOOK_NOT_FOUND', 'Livre introuvable.');
        }
        throw new HttpError(409, 'BOOK_ALREADY_REVIEWED', 'Ce livre a déjà été examiné.');
      }
      response.json({ message: 'Décision de modération enregistrée.' });
    },
  );

  router.get(
    '/admin/settings/commission',
    auth,
    requireRole('admin'),
    async (_request, response) => {
      const [settings] = await pool.execute(
        `SELECT setting_value, updated_at
         FROM platform_settings WHERE setting_key = 'commission_percent'`,
      );
      const setting = settings[0];
      response.json({
        configured: setting?.setting_value !== null && setting?.setting_value !== undefined,
        percent: setting?.setting_value === null || setting === undefined
          ? null
          : Number(setting.setting_value),
        updatedAt: setting?.updated_at ?? null,
      });
    },
  );

  router.put(
    '/admin/settings/commission',
    auth,
    requireRole('admin'),
    async (request, response) => {
      const { percent } = commissionSchema.parse(request.body);
      const normalizedPercent = percent.toFixed(2);
      await pool.execute(
        `INSERT INTO platform_settings (setting_key, setting_value, updated_by)
         VALUES ('commission_percent', ?, ?)
         ON DUPLICATE KEY UPDATE
           setting_value = VALUES(setting_value),
           updated_by = VALUES(updated_by)`,
        [normalizedPercent, request.user.id],
      );
      response.json({
        configured: true,
        percent: Number(normalizedPercent),
      });
    },
  );

  router.get(
    '/admin/settings/payment-provider',
    auth,
    requireRole('admin'),
    (_request, response) => {
      response.json({
      provider: 'SasPay',
      environment: saspayEnvironment,
      configured: saspay !== null,
        currency: 'XOF',
        automaticPayouts: false,
      });
    },
  );

  router.get('/admin/dashboard', auth, requireRole('admin'), async (_request, response) => {
    const [users, books, sales, popularBooks] = await Promise.all([
      pool.execute(
        `SELECT role, status, COUNT(*) AS count
         FROM platform_users GROUP BY role, status`,
      ),
      pool.execute(
        `SELECT status, COUNT(*) AS count
         FROM platform_books GROUP BY status`,
      ),
      pool.execute(
        `SELECT currency, COUNT(*) AS paid_orders,
                SUM(amount) AS gross_sales, SUM(platform_fee) AS platform_revenue
         FROM platform_orders WHERE status = 'paid'
         GROUP BY currency ORDER BY currency`,
      ),
      pool.execute(
        `SELECT b.id, b.title, COUNT(o.id) AS sales_count
         FROM platform_books b
         JOIN platform_orders o ON o.book_id = b.id AND o.status = 'paid'
         GROUP BY b.id, b.title ORDER BY sales_count DESC LIMIT 10`,
      ),
    ]);
    response.json({
      users: users[0],
      books: books[0],
      salesByCurrency: sales[0],
      popularBooks: popularBooks[0],
    });
  });

  return router;
}

export function createApp({
  pool,
  jwtSecret,
  corsOrigins = [],
  privateFilesDirectory,
  saspay = null,
  saspayEnvironment = 'sandbox',
  mailApiKey = '',
  mailFromEmail = '',
  mailFromName = 'Application Livre',
  publicApiUrl = '',
}) {
  if (!pool || typeof pool.execute !== 'function') {
    throw new TypeError('Une connexion MySQL est obligatoire.');
  }
  if (typeof jwtSecret !== 'string' || jwtSecret.length < 32) {
    throw new TypeError('Un secret JWT d’au moins 32 caractères est obligatoire.');
  }
  if (!privateFilesDirectory) {
    throw new TypeError('Un répertoire privé de stockage est obligatoire.');
  }

  const app = express();
  app.disable('x-powered-by');
  app.use(helmet());
  app.use(cors({
    origin: corsOrigins.length ? corsOrigins : false,
    methods: ['GET', 'POST', 'PATCH', 'PUT', 'DELETE', 'OPTIONS'],
    allowedHeaders: ['Authorization', 'Content-Type'],
    maxAge: 600,
  }));
  app.use(express.json({ limit: '32kb' }));
  app.use(express.urlencoded({ extended: false, limit: '10kb' }));
  app.use('/api', createApiRouter({
    pool,
    jwtSecret,
    privateFilesDirectory,
    saspay,
    saspayEnvironment,
    mailApiKey,
    mailFromEmail,
    mailFromName,
    publicApiUrl,
  }));

  app.use(notFoundHandler);
  app.use(errorHandler);

  return app;
}
