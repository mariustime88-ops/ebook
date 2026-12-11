CREATE TABLE IF NOT EXISTS platform_book_favorites (
  user_id BIGINT UNSIGNED NOT NULL,
  book_id BIGINT UNSIGNED NOT NULL,
  created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (user_id, book_id),
  KEY ix_platform_book_favorites_book (book_id, user_id),
  CONSTRAINT fk_platform_book_favorites_user
    FOREIGN KEY (user_id) REFERENCES platform_users (id) ON DELETE CASCADE,
  CONSTRAINT fk_platform_book_favorites_book
    FOREIGN KEY (book_id) REFERENCES platform_books (id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS platform_book_reviews (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  user_id BIGINT UNSIGNED NOT NULL,
  book_id BIGINT UNSIGNED NOT NULL,
  rating TINYINT UNSIGNED NOT NULL,
  review_text VARCHAR(1000) NULL,
  created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  UNIQUE KEY uq_platform_book_reviews_user_book (user_id, book_id),
  KEY ix_platform_book_reviews_book_created (book_id, created_at),
  CONSTRAINT fk_platform_book_reviews_user
    FOREIGN KEY (user_id) REFERENCES platform_users (id) ON DELETE CASCADE,
  CONSTRAINT fk_platform_book_reviews_book
    FOREIGN KEY (book_id) REFERENCES platform_books (id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS platform_notifications (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  user_id BIGINT UNSIGNED NOT NULL,
  event_key VARCHAR(190) NOT NULL,
  notification_type ENUM('account', 'purchase', 'review') NOT NULL,
  title VARCHAR(160) NOT NULL,
  message VARCHAR(500) NOT NULL,
  book_id BIGINT UNSIGNED NULL,
  read_at TIMESTAMP NULL,
  created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  UNIQUE KEY uq_platform_notifications_user_event (user_id, event_key),
  KEY ix_platform_notifications_user_created (user_id, created_at),
  CONSTRAINT fk_platform_notifications_user
    FOREIGN KEY (user_id) REFERENCES platform_users (id) ON DELETE CASCADE,
  CONSTRAINT fk_platform_notifications_book
    FOREIGN KEY (book_id) REFERENCES platform_books (id) ON DELETE SET NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS platform_reader_progress (
  user_id BIGINT UNSIGNED NOT NULL,
  book_id BIGINT UNSIGNED NOT NULL,
  pdf_page INT UNSIGNED NOT NULL DEFAULT 1,
  docx_offset DECIMAL(14, 3) UNSIGNED NOT NULL DEFAULT 0,
  docx_paragraph INT UNSIGNED NOT NULL DEFAULT 0,
  updated_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (user_id, book_id),
  CONSTRAINT fk_platform_reader_progress_user
    FOREIGN KEY (user_id) REFERENCES platform_users (id) ON DELETE CASCADE,
  CONSTRAINT fk_platform_reader_progress_book
    FOREIGN KEY (book_id) REFERENCES platform_books (id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
