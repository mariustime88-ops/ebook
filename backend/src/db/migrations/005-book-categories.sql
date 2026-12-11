CREATE TABLE IF NOT EXISTS platform_categories (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  name VARCHAR(100) NOT NULL,
  slug VARCHAR(120) NOT NULL,
  is_active TINYINT(1) NOT NULL DEFAULT 1,
  created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  UNIQUE KEY uq_platform_categories_name (name),
  UNIQUE KEY uq_platform_categories_slug (slug),
  KEY ix_platform_categories_active (is_active, id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

INSERT IGNORE INTO platform_categories (name, slug)
VALUES
  ('Romans et nouvelles', 'romans-et-nouvelles'),
  ('Éducation et manuels', 'education-et-manuels'),
  ('Jeunesse', 'jeunesse'),
  ('Développement personnel', 'developpement-personnel'),
  ('Religion et spiritualité', 'religion-et-spiritualite'),
  ('Histoire et culture', 'histoire-et-culture'),
  ('Business et entrepreneuriat', 'business-et-entrepreneuriat'),
  ('Poésie et théâtre', 'poesie-et-theatre'),
  ('Sciences et technologie', 'sciences-et-technologie'),
  ('Autres', 'autres');

ALTER TABLE platform_books
  ADD COLUMN category_id BIGINT UNSIGNED NULL AFTER author_id;

ALTER TABLE platform_books
  ADD KEY ix_platform_books_category_status_created (category_id, status, created_at);

ALTER TABLE platform_books
  ADD CONSTRAINT fk_platform_books_category
    FOREIGN KEY (category_id) REFERENCES platform_categories (id) ON DELETE SET NULL;
