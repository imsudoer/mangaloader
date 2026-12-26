//! Reading progress, history, streaks, recaps and recommendations.

use crate::api::models::{
    AchievementMangaStat, AchievementSnapshot, ChapterHistory, ContinueReadingItem, Genre,
    GenreCount, MangaRecapData, ReadingActivity, ReadingActivityDay, ReadingHistoryItem,
    ReadingPosition, ReadingSessionInfo, ReadingStatistics, ReadingStreakInfo, RecapMangaItem,
    RecommendedManga, TimeOfDayDistribution,
};
use crate::api::storage::with_conn;
use anyhow::Result;
use chrono::Datelike;
use rusqlite::{params, Connection, OptionalExtension};

pub(crate) fn save_reading_progress(progress: ReadingPosition) -> Result<()> {
    with_conn(|conn| save_reading_progress_for_conn(conn, &progress))
}

fn save_reading_progress_for_conn(conn: &Connection, progress: &ReadingPosition) -> Result<()> {
    conn.execute(
        "INSERT OR REPLACE INTO reading_progress (manga_id, chapter_volume, chapter_number, page_index, scroll_position, last_read_at)
         VALUES (?1, ?2, ?3, ?4, ?5, datetime('now', 'localtime'))",
        params![progress.manga_id, progress.chapter_volume, progress.chapter_number, progress.page_index, progress.scroll_position],
    )?;
    // Reading a title again brings it back into Continue Reading.
    conn.execute(
        "DELETE FROM hidden_continue_reading WHERE manga_id = ?1",
        params![progress.manga_id],
    )?;

    // Auto-enroll into user_lists if not already present
    let has_list: bool = conn
        .query_row(
            "SELECT COUNT(1) FROM user_lists WHERE manga_id = ?1",
            params![progress.manga_id],
            |r| r.get::<_, i32>(0),
        )
        .map(|c| c > 0)
        .unwrap_or(false);

    if !has_list {
        let _ = conn.execute(
            "INSERT OR IGNORE INTO user_lists (manga_id, list_type, added_at) VALUES (?1, 'reading', datetime('now'))",
            params![progress.manga_id],
        );
    }

    Ok(())
}

pub(crate) fn get_reading_progress(manga_id: i64) -> Result<Option<ReadingPosition>> {
    with_conn(|conn| {
        let mut stmt = conn.prepare("SELECT * FROM reading_progress WHERE manga_id = ?1")?;
        let row = stmt
            .query_row(params![manga_id], |row| {
                Ok(ReadingPosition {
                    manga_id: row.get("manga_id")?,
                    chapter_volume: row.get("chapter_volume")?,
                    chapter_number: row.get("chapter_number")?,
                    page_index: row.get("page_index")?,
                    scroll_position: row.get("scroll_position")?,
                    last_read_at: row.get("last_read_at")?,
                })
            })
            .optional()?;
        Ok(row)
    })
}

pub(crate) fn mark_chapter_read(
    manga_id: i64,
    volume: String,
    number: String,
    page_index: i64,
    total_pages: i64,
    is_completed: bool,
) -> Result<()> {
    let was_completed = with_conn(|conn| {
        let previous: Option<bool> = conn
            .query_row(
                "SELECT is_completed FROM chapter_history WHERE manga_id = ?1 AND volume = ?2 AND number = ?3",
                params![manga_id, volume, number],
                |row| row.get(0),
            )
            .optional()?;

        conn.execute(
            "INSERT OR REPLACE INTO chapter_history (manga_id, volume, number, page_index, total_pages, is_completed, last_read_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, datetime('now', 'localtime'))",
            params![manga_id, volume, number, page_index, total_pages, is_completed],
        )?;

        Ok(previous.unwrap_or(false))
    })?;

    // Progress is persisted repeatedly while the last page is open; the streak must
    // only advance on the transition to a completed chapter, otherwise the daily
    // counter grows on every save tick.
    if is_completed && !was_completed {
        let _ = record_chapter_read_for_streak();
    }
    Ok(())
}

/// Streaks are a human-facing concept: the day rolls over at local midnight, not at
/// UTC midnight, otherwise a chapter read at 01:00 Moscow time would still count as
/// yesterday and silently break the streak.
fn local_date(days_ago: i64) -> String {
    (chrono::Local::now() - chrono::Duration::days(days_ago))
        .format("%Y-%m-%d")
        .to_string()
}

pub(crate) fn get_reading_streak() -> Result<ReadingStreakInfo> {
    with_conn(get_reading_streak_for_conn)
}

fn get_reading_streak_for_conn(conn: &Connection) -> Result<ReadingStreakInfo> {
    let row = conn
        .query_row(
            "SELECT current_streak, max_streak, last_read_date, today_chapters_count, total_days_read, total_chapters_read, history_json
             FROM reading_streak WHERE id = 1",
            [],
            |row| {
                let hist_str: String =
                    row.get("history_json").unwrap_or_else(|_| "[]".to_string());
                let history_dates: Vec<String> =
                    serde_json::from_str(&hist_str).unwrap_or_default();
                Ok(ReadingStreakInfo {
                    current_streak: row.get("current_streak")?,
                    max_streak: row.get("max_streak")?,
                    last_read_date: row.get("last_read_date")?,
                    today_chapters_count: row.get("today_chapters_count")?,
                    is_active_today: false,
                    total_days_read: row.get("total_days_read")?,
                    total_chapters_read: row.get("total_chapters_read")?,
                    history_dates,
                })
            },
        )
        .optional()?;

    let today_str = local_date(0);
    let yesterday_str = local_date(1);

    match row {
        Some(mut info) => {
            if info.last_read_date == today_str {
                info.is_active_today = true;
            } else if info.last_read_date == yesterday_str {
                info.is_active_today = false;
            } else if !info.last_read_date.is_empty() {
                info.current_streak = 0;
                info.today_chapters_count = 0;
                info.is_active_today = false;
                // Persist the break so every reader (widget, background worker,
                // notifications) sees the expired streak instead of reviving the
                // stale positive counter stored from the last read day.
                conn.execute(
                    "UPDATE reading_streak
                     SET current_streak = 0, today_chapters_count = 0
                     WHERE id = 1",
                    [],
                )?;
            }
            Ok(info)
        }
        None => Ok(ReadingStreakInfo {
            current_streak: 0,
            max_streak: 0,
            last_read_date: String::new(),
            today_chapters_count: 0,
            is_active_today: false,
            total_days_read: 0,
            total_chapters_read: 0,
            history_dates: Vec::new(),
        }),
    }
}

pub(crate) fn record_chapter_read_for_streak() -> Result<ReadingStreakInfo> {
    with_conn(|conn| {
        let today_str = local_date(0);
        let yesterday_str = local_date(1);

        let existing = conn
            .query_row(
                "SELECT current_streak, max_streak, last_read_date, today_chapters_count, total_days_read, total_chapters_read, history_json
                 FROM reading_streak WHERE id = 1",
                [],
                |row| {
                    let hist_str: String =
                        row.get("history_json").unwrap_or_else(|_| "[]".to_string());
                    let history_dates: Vec<String> =
                        serde_json::from_str(&hist_str).unwrap_or_default();
                    Ok((
                        row.get::<_, i64>("current_streak")?,
                        row.get::<_, i64>("max_streak")?,
                        row.get::<_, String>("last_read_date")?,
                        row.get::<_, i64>("today_chapters_count")?,
                        row.get::<_, i64>("total_days_read")?,
                        row.get::<_, i64>("total_chapters_read")?,
                        history_dates,
                    ))
                },
            )
            .optional()?;

        let (new_streak, new_max, today_count, total_days, total_chaps, history_dates) =
            match existing {
                Some((curr_streak, max_s, last_date, t_count, tot_days, tot_chaps, mut h_dates)) => {
                    if last_date == today_str {
                        (curr_streak, max_s, t_count + 1, tot_days, tot_chaps + 1, h_dates)
                    } else if last_date == yesterday_str {
                        let s = curr_streak + 1;
                        let m = max_s.max(s);
                        if !h_dates.contains(&today_str) {
                            h_dates.push(today_str.clone());
                            if h_dates.len() > 60 {
                                h_dates.remove(0);
                            }
                        }
                        (s, m, 1, tot_days + 1, tot_chaps + 1, h_dates)
                    } else {
                        let s = 1;
                        let m = max_s.max(1);
                        if !h_dates.contains(&today_str) {
                            h_dates.push(today_str.clone());
                            if h_dates.len() > 60 {
                                h_dates.remove(0);
                            }
                        }
                        (s, m, 1, tot_days + 1, tot_chaps + 1, h_dates)
                    }
                }
                None => {
                    let s = 1;
                    let m = 1;
                    let h_dates = vec![today_str.clone()];
                    (s, m, 1, 1, 1, h_dates)
                }
            };

        let hist_json = serde_json::to_string(&history_dates).unwrap_or_else(|_| "[]".to_string());

        conn.execute(
            "INSERT INTO reading_streak (id, current_streak, max_streak, last_read_date, today_chapters_count, total_days_read, total_chapters_read, history_json)
             VALUES (1, ?1, ?2, ?3, ?4, ?5, ?6, ?7)
             ON CONFLICT(id) DO UPDATE SET
                current_streak=excluded.current_streak,
                max_streak=excluded.max_streak,
                last_read_date=excluded.last_read_date,
                today_chapters_count=excluded.today_chapters_count,
                total_days_read=excluded.total_days_read,
                total_chapters_read=excluded.total_chapters_read,
                history_json=excluded.history_json",
            params![new_streak, new_max, today_str, today_count, total_days, total_chaps, hist_json],
        )?;

        Ok(ReadingStreakInfo {
            current_streak: new_streak,
            max_streak: new_max,
            last_read_date: today_str,
            today_chapters_count: today_count,
            is_active_today: true,
            total_days_read: total_days,
            total_chapters_read: total_chaps,
            history_dates,
        })
    })
}

pub(crate) fn sync_reading_streak(days: i64) -> Result<ReadingStreakInfo> {
    with_conn(|conn| {
        let today_str = local_date(0);
        let max_s = days.max(1);
        let mut history_dates = Vec::new();
        let count = 7.min(days);
        for i in (0..count).rev() {
            history_dates.push(local_date(i));
        }
        let hist_json = serde_json::to_string(&history_dates).unwrap_or_else(|_| "[]".to_string());

        conn.execute(
            "INSERT INTO reading_streak (id, current_streak, max_streak, last_read_date, today_chapters_count, total_days_read, total_chapters_read, history_json)
             VALUES (1, ?1, ?2, ?3, 1, ?4, ?5, ?6)
             ON CONFLICT(id) DO UPDATE SET
                current_streak=excluded.current_streak,
                max_streak=MAX(max_streak, excluded.max_streak),
                last_read_date=excluded.last_read_date,
                today_chapters_count=excluded.today_chapters_count,
                total_days_read=MAX(total_days_read, excluded.total_days_read),
                total_chapters_read=MAX(total_chapters_read, excluded.total_chapters_read),
                history_json=excluded.history_json",
            params![days, max_s, today_str, days, days * 3, hist_json],
        )?;

        Ok(ReadingStreakInfo {
            current_streak: days,
            max_streak: max_s,
            last_read_date: today_str,
            today_chapters_count: 1,
            is_active_today: true,
            total_days_read: days,
            total_chapters_read: days * 3,
            history_dates,
        })
    })
}

fn chapter_history_for_conn(conn: &Connection, manga_id: i64) -> Result<Vec<ChapterHistory>> {
    // chapter_history stores one row per chapter; callers take the first row as
    // "where to continue", so the newest read must come first. The rowid tie-break
    // decides chapters touched within the same second.
    let mut stmt = conn.prepare(
        "SELECT * FROM chapter_history WHERE manga_id = ?1
         ORDER BY datetime(last_read_at) DESC, rowid DESC",
    )?;
    let iter = stmt.query_map(params![manga_id], |row| {
        Ok(ChapterHistory {
            manga_id: row.get("manga_id")?,
            volume: row.get("volume")?,
            number: row.get("number")?,
            page_index: row.get("page_index")?,
            total_pages: row.get("total_pages")?,
            is_completed: row.get("is_completed")?,
            last_read_at: row.get("last_read_at")?,
        })
    })?;

    let mut res = Vec::new();
    for r in iter {
        res.push(r?);
    }
    Ok(res)
}

pub(crate) fn get_chapter_history(manga_id: i64) -> Result<Vec<ChapterHistory>> {
    with_conn(|conn| chapter_history_for_conn(conn, manga_id))
}

pub(crate) fn get_reading_statistics() -> Result<ReadingStatistics> {
    with_conn(|conn| {
        // 1. Total chapters read and pages read
        let (total_chaps_read, total_pages_read): (i64, i64) = conn
            .query_row(
                "SELECT COUNT(1), COALESCE(SUM(total_pages), 0) FROM chapter_history WHERE is_completed = 1",
                [],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .unwrap_or((0, 0));

        // 2. Library counts
        let completed_count: i64 = conn
            .query_row(
                "SELECT COUNT(1) FROM user_lists WHERE list_type = 'completed'",
                [],
                |row| row.get(0),
            )
            .unwrap_or(0);

        let in_progress_count: i64 = conn
            .query_row(
                "SELECT COUNT(1) FROM user_lists WHERE list_type = 'reading'",
                [],
                |row| row.get(0),
            )
            .unwrap_or(0);

        let total_lib_count: i64 = conn
            .query_row("SELECT COUNT(DISTINCT manga_id) FROM user_lists", [], |row| row.get(0))
            .unwrap_or(0);

        let total_downloads: i64 = conn
            .query_row("SELECT COUNT(1) FROM downloaded_chapters", [], |row| row.get(0))
            .unwrap_or(0);

        // 3. Streak info
        let (cur_streak, max_streak, total_active_days): (i64, i64, i64) = conn
            .query_row(
                "SELECT current_streak, max_streak, total_days_read FROM reading_streak WHERE id = 1",
                [],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
            .unwrap_or((0, 0, 0));

        // 4. Genre breakdown
        let mut genre_counts: std::collections::HashMap<String, i64> =
            std::collections::HashMap::new();
        let mut stmt = conn.prepare(
            "SELECT genres_json FROM manga WHERE id IN (SELECT DISTINCT manga_id FROM chapter_history)",
        )?;
        let rows = stmt.query_map([], |row| row.get::<_, String>(0))?;
        for json_str in rows.flatten() {
            if let Ok(genres) = serde_json::from_str::<Vec<Genre>>(&json_str) {
                for g in genres {
                    *genre_counts.entry(g.name).or_insert(0) += 1;
                }
            }
        }

        let total_genres_weight: i64 = genre_counts.values().sum();
        let mut top_genres: Vec<GenreCount> = genre_counts
            .into_iter()
            .map(|(name, count)| {
                let pct = if total_genres_weight > 0 {
                    (count as f64 / total_genres_weight as f64) * 100.0
                } else {
                    0.0
                };
                GenreCount { name, count, percentage: (pct * 10.0).round() / 10.0 }
            })
            .collect();
        top_genres.sort_by_key(|a| std::cmp::Reverse(a.count));
        top_genres.truncate(8);

        // 5. Time of day distribution
        let mut time_stmt = conn.prepare("SELECT strftime('%H', last_read_at) FROM chapter_history")?;
        let time_rows = time_stmt.query_map([], |row| row.get::<_, Option<String>>(0))?;
        let mut night = 0i64;
        let mut morning = 0i64;
        let mut afternoon = 0i64;
        let mut evening = 0i64;

        for tr in time_rows {
            if let Ok(Some(h_str)) = tr {
                if let Ok(h) = h_str.parse::<i32>() {
                    if h < 6 {
                        night += 1;
                    } else if h < 12 {
                        morning += 1;
                    } else if h < 18 {
                        afternoon += 1;
                    } else {
                        evening += 1;
                    }
                }
            }
        }

        Ok(ReadingStatistics {
            total_chapters_read: total_chaps_read,
            total_pages_read,
            completed_manga_count: completed_count,
            in_progress_manga_count: in_progress_count,
            total_library_count: total_lib_count,
            total_downloaded_chapters: total_downloads,
            current_streak_days: cur_streak,
            max_streak_days: max_streak,
            total_active_days,
            top_genres,
            time_of_day: TimeOfDayDistribution {
                night_count: night,
                morning_count: morning,
                afternoon_count: afternoon,
                evening_count: evening,
            },
        })
    })
}

pub(crate) fn get_reading_activity(days: i64) -> Result<ReadingActivity> {
    with_conn(|conn| reading_activity_for_conn(conn, days))
}

fn reading_activity_for_conn(conn: &rusqlite::Connection, days: i64) -> Result<ReadingActivity> {
    let window_days = days.clamp(1, 3650);
    let today = chrono::Local::now().date_naive();
    let requested_since = today - chrono::Duration::days(window_days - 1);

    // Weeks in the grid are Monday-first. Totals are fetched from the previous
    // Monday so they stay complete even when the caller asks for a short window.
    let weekday_offset = today.weekday().num_days_from_monday() as i64;
    let this_week_start = today - chrono::Duration::days(weekday_offset);
    let last_week_start = this_week_start - chrono::Duration::days(7);
    let fetch_since = requested_since.min(last_week_start);

    let today_str = today.format("%Y-%m-%d").to_string();
    let requested_since_str = requested_since.format("%Y-%m-%d").to_string();
    let this_week_start_str = this_week_start.format("%Y-%m-%d").to_string();
    let last_week_start_str = last_week_start.format("%Y-%m-%d").to_string();

    let mut stmt = conn.prepare(
        "SELECT date(last_read_at) AS d, COUNT(1)
         FROM chapter_history
         WHERE is_completed = 1 AND date(last_read_at) >= ?1 AND date(last_read_at) <= ?2
         GROUP BY d
         ORDER BY d",
    )?;
    let rows = stmt.query_map(
        params![fetch_since.format("%Y-%m-%d").to_string(), today_str],
        |row| {
            Ok(ReadingActivityDay {
                date: row.get(0)?,
                chapters: row.get(1)?,
            })
        },
    )?;

    let mut activity_days = Vec::new();
    let mut this_week_chapters = 0i64;
    let mut last_week_chapters = 0i64;

    for row in rows {
        let day = row?;
        if day.date.is_empty() {
            continue;
        }
        if day.date >= last_week_start_str && day.date < this_week_start_str {
            last_week_chapters += day.chapters;
        } else if day.date >= this_week_start_str {
            this_week_chapters += day.chapters;
        }
        if day.date >= requested_since_str {
            activity_days.push(day);
        }
    }

    Ok(ReadingActivity {
        days: activity_days,
        this_week_chapters,
        last_week_chapters,
    })
}

pub(crate) fn get_manga_recap() -> Result<MangaRecapData> {
    with_conn(|conn| {
        // Total chapters & pages read from chapter_history
        let (total_chapters_read, total_pages_read): (i64, i64) = conn
            .query_row(
                "SELECT COUNT(*), COALESCE(SUM(total_pages), 0) FROM chapter_history WHERE is_completed = 1 OR page_index > 0",
                [],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .unwrap_or((0, 0));

        // Reading streak stats
        let (current_streak, max_streak, total_days): (i64, i64, i64) = conn
            .query_row(
                "SELECT current_streak, max_streak, total_days_read FROM reading_streak WHERE id = 1",
                [],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
            .unwrap_or((0, 0, 0));

        // Top read manga
        let mut stmt_manga = conn.prepare(
            "SELECT m.id, m.name, m.rus_name, m.cover_url, COUNT(h.number) as chaps_count
             FROM chapter_history h
             JOIN manga m ON h.manga_id = m.id
             GROUP BY m.id
             ORDER BY chaps_count DESC
             LIMIT 5",
        )?;

        let manga_rows = stmt_manga.query_map([], |row| {
            Ok(RecapMangaItem {
                manga_id: row.get(0)?,
                name: row.get(1)?,
                rus_name: row.get(2)?,
                cover_url: row.get(3)?,
                chapters_read: row.get(4)?,
            })
        })?;

        let mut top_manga = Vec::new();
        for item in manga_rows.flatten() {
            top_manga.push(item);
        }

        // Top genres
        let mut stmt_genres = conn.prepare(
            "SELECT m.genres_json FROM chapter_history h
             JOIN manga m ON h.manga_id = m.id
             WHERE m.genres_json IS NOT NULL AND m.genres_json != '[]'",
        )?;

        let mut genre_counts: std::collections::HashMap<String, i64> =
            std::collections::HashMap::new();
        let mut total_genre_hits = 0i64;

        let genre_rows = stmt_genres.query_map([], |row| {
            let json_str: String = row.get(0)?;
            Ok(json_str)
        })?;

        for json_str in genre_rows.flatten() {
            if let Ok(genres) = serde_json::from_str::<Vec<Genre>>(&json_str) {
                for g in genres {
                    *genre_counts.entry(g.name).or_insert(0) += 1;
                    total_genre_hits += 1;
                }
            }
        }

        let mut top_genres: Vec<GenreCount> = genre_counts
            .into_iter()
            .map(|(name, count)| {
                let pct = if total_genre_hits > 0 {
                    (count as f64 / total_genre_hits as f64) * 100.0
                } else {
                    0.0
                };
                GenreCount {
                    name,
                    count,
                    percentage: (pct * 10.0).round() / 10.0,
                }
            })
            .collect();

        top_genres.sort_by_key(|a| std::cmp::Reverse(a.count));
        top_genres.truncate(5);

        // Time of day distribution from chapter_history
        let mut stmt_time =
            conn.prepare("SELECT strftime('%H', last_read_at) as read_hour FROM chapter_history")?;

        let mut night = 0i64;
        let mut morning = 0i64;
        let mut afternoon = 0i64;
        let mut evening = 0i64;

        let time_rows = stmt_time.query_map([], |row| {
            let hour_str: Option<String> = row.get(0)?;
            Ok(hour_str.and_then(|s| s.parse::<i64>().ok()).unwrap_or(12))
        })?;

        for hour in time_rows.flatten() {
            if hour < 6 {
                night += 1;
            } else if hour < 12 {
                morning += 1;
            } else if hour < 18 {
                afternoon += 1;
            } else {
                evening += 1;
            }
        }

        let total_session_seconds: i64 = conn
            .query_row("SELECT COALESCE(SUM(session_seconds), 0) FROM reading_sessions", [], |row| {
                row.get(0)
            })
            .unwrap_or(0);

        let estimated_reading_hours = if total_session_seconds > 0 {
            total_session_seconds as f64 / 3600.0
        } else {
            (total_chapters_read as f64 * 3.5) / 60.0
        };

        Ok(MangaRecapData {
            total_chapters_read,
            total_pages_read,
            estimated_reading_hours: (estimated_reading_hours * 10.0).round() / 10.0,
            current_streak,
            max_streak,
            active_days_count: total_days,
            top_genres,
            top_manga,
            time_of_day: TimeOfDayDistribution {
                night_count: night,
                morning_count: morning,
                afternoon_count: afternoon,
                evening_count: evening,
            },
        })
    })
}

pub(crate) fn record_reading_session(manga_id: i64, seconds: i64) -> Result<()> {
    if seconds <= 0 {
        return Ok(());
    }
    with_conn(|conn| {
        conn.execute(
            "INSERT INTO reading_sessions (manga_id, session_seconds, started_at) VALUES (?1, ?2, datetime('now'))",
            params![manga_id, seconds],
        )?;
        Ok(())
    })
}

pub(crate) fn get_reading_session_stats() -> Result<ReadingSessionInfo> {
    with_conn(|conn| {
        let total_seconds: i64 = conn
            .query_row(
                "SELECT COALESCE(SUM(session_seconds), 0) FROM reading_sessions",
                [],
                |row| row.get(0),
            )
            .unwrap_or(0);

        let total_sessions: i64 = conn
            .query_row("SELECT COUNT(1) FROM reading_sessions", [], |row| row.get(0))
            .unwrap_or(0);

        let today_seconds: i64 = conn
            .query_row(
                "SELECT COALESCE(SUM(session_seconds), 0) FROM reading_sessions WHERE date(started_at) = date('now')",
                [],
                |row| row.get(0),
            )
            .unwrap_or(0);

        let week_seconds: i64 = conn
            .query_row(
                "SELECT COALESCE(SUM(session_seconds), 0) FROM reading_sessions WHERE started_at >= datetime('now', '-7 days')",
                [],
                |row| row.get(0),
            )
            .unwrap_or(0);

        let avg = if total_sessions > 0 {
            total_seconds / total_sessions
        } else {
            0
        };

        Ok(ReadingSessionInfo {
            total_reading_seconds: total_seconds,
            total_sessions,
            avg_session_seconds: avg,
            today_reading_seconds: today_seconds,
            week_reading_seconds: week_seconds,
        })
    })
}

pub(crate) fn get_reading_history(limit: i64, offset: i64) -> Result<Vec<ReadingHistoryItem>> {
    with_conn(|conn| {
        let mut stmt = conn.prepare(
            "SELECT ch.manga_id, m.slug_url, m.name, m.rus_name, m.cover_url,
                    ch.volume, ch.number, ch.is_completed, ch.last_read_at,
                    ch.total_pages, ch.page_index
             FROM chapter_history ch
             JOIN manga m ON m.id = ch.manga_id
             ORDER BY ch.last_read_at DESC
             LIMIT ?1 OFFSET ?2"
        )?;

        let iter = stmt.query_map(params![limit, offset], |row| {
            Ok(ReadingHistoryItem {
                manga_id: row.get("manga_id")?,
                slug_url: row.get("slug_url")?,
                name: row.get("name")?,
                rus_name: row.get("rus_name")?,
                cover_url: row.get("cover_url")?,
                volume: row.get("volume")?,
                number: row.get("number")?,
                is_completed: row.get("is_completed")?,
                last_read_at: row.get("last_read_at")?,
                total_pages: row.get("total_pages")?,
                page_index: row.get("page_index")?,
            })
        })?;

        let mut list = Vec::new();
        for i in iter.flatten() {
            list.push(i);
        }
        Ok(list)
    })
}

pub(crate) fn delete_reading_history_item(
    manga_id: i64,
    volume: &str,
    number: &str,
) -> Result<()> {
    with_conn(|conn| {
        conn.execute(
            "DELETE FROM chapter_history WHERE manga_id = ?1 AND volume = ?2 AND number = ?3",
            params![manga_id, volume, number],
        )?;
        Ok(())
    })
}

pub(crate) fn clear_reading_history() -> Result<()> {
    with_conn(|conn| {
        conn.execute("DELETE FROM chapter_history", [])?;
        Ok(())
    })
}

pub(crate) fn get_recommendations(limit: i64) -> Result<Vec<RecommendedManga>> {
    with_conn(|conn| {
        let mut stmt = conn.prepare(
            "SELECT m.genres_json FROM manga m
             JOIN user_lists ul ON ul.manga_id = m.id
             WHERE ul.list_type IN ('reading', 'completed', 'favorites')"
        )?;

        let mut genre_weights: std::collections::HashMap<String, i64> =
            std::collections::HashMap::new();
        let rows = stmt.query_map([], |row| {
            let json_str: String = row.get(0)?;
            Ok(json_str)
        })?;

        for r in rows.flatten() {
            if let Ok(genres) = serde_json::from_str::<Vec<Genre>>(&r) {
                for g in genres {
                    *genre_weights.entry(g.name).or_insert(0) += 1;
                }
            }
        }

        if genre_weights.is_empty() {
            let mut pop_stmt = conn.prepare(
                "SELECT m.id, m.slug_url, m.name, m.rus_name, m.cover_url, m.cover_thumb_url, m.manga_type, m.rating_average
                 FROM manga m
                 ORDER BY CAST(m.rating_votes AS INTEGER) DESC
                 LIMIT ?1"
            )?;
            let pop_rows = pop_stmt.query_map(params![limit], |row| {
                Ok(RecommendedManga {
                    manga_id: row.get("id")?,
                    slug_url: row.get("slug_url")?,
                    name: row.get("name")?,
                    rus_name: row.get("rus_name")?,
                    cover_url: row.get("cover_url")?,
                    cover_thumb_url: row.get("cover_thumb_url")?,
                    manga_type: row.get("manga_type")?,
                    rating_average: row.get("rating_average")?,
                    score: 10.0,
                    reason: "Популярно среди читателей".to_string(),
                })
            })?;
            return Ok(pop_rows.flatten().collect());
        }

        let mut cand_stmt = conn.prepare(
            "SELECT m.id, m.slug_url, m.name, m.rus_name, m.cover_url, m.cover_thumb_url, m.manga_type, m.rating_average, m.genres_json
             FROM manga m
             WHERE m.id NOT IN (
                 SELECT manga_id FROM user_lists WHERE list_type IN ('reading', 'completed', 'dropped')
             )"
        )?;

        let mut scored_list: Vec<RecommendedManga> = Vec::new();
        let cand_rows = cand_stmt.query_map([], |row| {
            let genres_json: String = row.get("genres_json")?;
            let rating_str: String = row.get("rating_average")?;
            let rating: f64 = rating_str.parse().unwrap_or(0.0);
            let id: i64 = row.get("id")?;
            let slug_url: String = row.get("slug_url")?;
            let name: String = row.get("name")?;
            let rus_name: String = row.get("rus_name")?;
            let cover_url: String = row.get("cover_url")?;
            let cover_thumb_url: String = row.get("cover_thumb_url")?;
            let manga_type: String = row.get("manga_type")?;

            Ok((id, slug_url, name, rus_name, cover_url, cover_thumb_url, manga_type, rating_str, rating, genres_json))
        })?;

        for item in cand_rows.flatten() {
            let (id, slug_url, name, rus_name, cover_url, cover_thumb_url, manga_type, rating_str, rating, genres_json) = item;
            let mut score = rating * 0.5;
            let mut top_matching_genre = String::new();
            let mut max_g_weight = 0;

            if let Ok(genres) = serde_json::from_str::<Vec<Genre>>(&genres_json) {
                for g in genres {
                    if let Some(&w) = genre_weights.get(&g.name) {
                        score += (w as f64) * 2.0;
                        if w > max_g_weight {
                            max_g_weight = w;
                            top_matching_genre = g.name;
                        }
                    }
                }
            }

            if score > 0.0 {
                let reason = if !top_matching_genre.is_empty() {
                    format!("Похоже на ваши любимые тайтлы ({})", top_matching_genre)
                } else {
                    "Высокий рейтинг".to_string()
                };

                scored_list.push(RecommendedManga {
                    manga_id: id,
                    slug_url,
                    name,
                    rus_name,
                    cover_url,
                    cover_thumb_url,
                    manga_type,
                    rating_average: rating_str,
                    score,
                    reason,
                });
            }
        }

        scored_list.sort_by(|a, b| b.score.partial_cmp(&a.score).unwrap_or(std::cmp::Ordering::Equal));
        scored_list.truncate(limit as usize);

        Ok(scored_list)
    })
}

pub(crate) fn get_continue_reading_manga() -> Result<Vec<ContinueReadingItem>> {
    with_conn(continue_reading_for_conn)
}

fn continue_reading_for_conn(conn: &Connection) -> Result<Vec<ContinueReadingItem>> {
    let mut stmt = conn.prepare(
        "SELECT m.id, m.slug_url, m.name, m.rus_name, m.cover_url, m.chapters_count,
                rp.chapter_volume, rp.chapter_number, rp.last_read_at,
                (SELECT COUNT(1) FROM chapter_history ch WHERE ch.manga_id = m.id AND ch.is_completed = 1) as read_count
         FROM reading_progress rp
         JOIN manga m ON m.id = rp.manga_id
         LEFT JOIN hidden_continue_reading h ON h.manga_id = m.id
         WHERE h.manga_id IS NULL
         ORDER BY rp.last_read_at DESC"
    )?;

    let iter = stmt.query_map([], |row| {
        let total_chaps: i64 = row.get("chapters_count").unwrap_or(0);
        let read_chaps: i64 = row.get("read_count").unwrap_or(0);
        let unread = (total_chaps - read_chaps).max(0);

        Ok(ContinueReadingItem {
            manga_id: row.get("id")?,
            slug_url: row.get("slug_url")?,
            name: row.get("name")?,
            rus_name: row.get("rus_name")?,
            cover_url: row.get("cover_url")?,
            last_read_volume: row.get("chapter_volume")?,
            last_read_chapter: row.get("chapter_number")?,
            last_read_at: row.get("last_read_at")?,
            total_chapters: total_chaps,
            read_chapters: read_chaps,
            unread_count: unread,
            has_new_chapters: false,
            new_chapters_count: 0,
        })
    })?;

    let mut list = Vec::new();
    for item_res in iter {
        let item = item_res?;
        if item.total_chapters > 0 && item.read_chapters >= item.total_chapters {
            continue;
        }
        list.push(item);
    }

    Ok(list)
}

pub(crate) fn hide_continue_reading_manga(manga_id: i64) -> Result<()> {
    with_conn(|conn| hide_continue_reading_for_conn(conn, manga_id))
}

fn hide_continue_reading_for_conn(conn: &Connection, manga_id: i64) -> Result<()> {
    conn.execute(
        "INSERT INTO hidden_continue_reading (manga_id, hidden_at)
         VALUES (?1, datetime('now'))
         ON CONFLICT(manga_id) DO UPDATE SET hidden_at = datetime('now')",
        params![manga_id],
    )?;
    Ok(())
}
pub(crate) fn get_achievement_snapshot() -> Result<AchievementSnapshot> {
    with_conn(|conn| {
        let (completed_chapters, total_pages_read): (i64, i64) = conn.query_row(
            "SELECT COUNT(1), COALESCE(SUM(CASE WHEN is_completed = 1 THEN total_pages ELSE page_index END), 0)
             FROM chapter_history WHERE is_completed = 1 OR page_index > 0",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )?;

        let (total_reading_seconds, max_session_seconds, total_sessions): (i64, i64, i64) = conn.query_row(
            "SELECT COALESCE(SUM(session_seconds), 0), COALESCE(MAX(session_seconds), 0), COUNT(1) FROM reading_sessions",
            [],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
        ).unwrap_or((0, 0, 0));

        let empty_str = String::new();
        let (first_read_at, last_read_at): (String, String) = conn.query_row(
            "SELECT COALESCE(MIN(last_read_at), ''), COALESCE(MAX(last_read_at), '') FROM chapter_history",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        ).unwrap_or((empty_str.clone(), empty_str.clone()));

        let mut reads_by_hour = vec![0i64; 24];
        if let Ok(mut stmt) = conn.prepare(
            "SELECT CAST(strftime('%H', last_read_at) AS INTEGER), COUNT(1)
             FROM chapter_history GROUP BY 1",
        ) {
            if let Ok(rows) = stmt.query_map([], |row| Ok((row.get::<_, i64>(0)?, row.get::<_, i64>(1)?))) {
                for (hour, count) in rows.flatten() {
                    if (0..24).contains(&hour) {
                        reads_by_hour[hour as usize] = count;
                    }
                }
            }
        }

        let mut reads_by_weekday = vec![0i64; 7];
        if let Ok(mut stmt) = conn.prepare(
            "SELECT CAST(strftime('%w', last_read_at) AS INTEGER), COUNT(1)
             FROM chapter_history GROUP BY 1",
        ) {
            if let Ok(rows) = stmt.query_map([], |row| Ok((row.get::<_, i64>(0)?, row.get::<_, i64>(1)?))) {
                for (weekday, count) in rows.flatten() {
                    // SQLite: Sunday = 0. The UI and achievements use Monday = 0.
                    reads_by_weekday[((weekday + 6) % 7) as usize] += count;
                }
            }
        }

        let mut reads_by_month = vec![0i64; 12];
        if let Ok(mut stmt) = conn.prepare(
            "SELECT CAST(strftime('%m', last_read_at) AS INTEGER), COUNT(1)
             FROM chapter_history GROUP BY 1",
        ) {
            if let Ok(rows) = stmt.query_map([], |row| Ok((row.get::<_, i64>(0)?, row.get::<_, i64>(1)?))) {
                for (month, count) in rows.flatten() {
                    if (1..=12).contains(&month) {
                        reads_by_month[(month - 1) as usize] = count;
                    }
                }
            }
        }

        let mut read_dates = Vec::new();
        if let Ok(mut stmt) = conn.prepare(
            "SELECT DISTINCT date(last_read_at) FROM chapter_history ORDER BY 1",
        ) {
            if let Ok(rows) = stmt.query_map([], |row| row.get::<_, String>(0)) {
                for date in rows.flatten() {
                    if !date.is_empty() {
                        read_dates.push(date);
                    }
                }
            }
        }

        let mut special: (i64, i64, i64, i64, i64, i64, i64, i64, i64) = (0, 0, 0, 0, 0, 0, 0, 0, 0);
        if let Ok(mut stmt) = conn.prepare(
            "SELECT
               SUM(CASE WHEN CAST(strftime('%H', last_read_at) AS INTEGER) < 6 THEN 1 ELSE 0 END),
               SUM(CASE WHEN CAST(strftime('%H', last_read_at) AS INTEGER) BETWEEN 5 AND 8 THEN 1 ELSE 0 END),
               SUM(CASE WHEN CAST(strftime('%H', last_read_at) AS INTEGER) >= 18 THEN 1 ELSE 0 END),
               SUM(CASE WHEN strftime('%w', last_read_at) IN ('0', '6') THEN 1 ELSE 0 END),
               SUM(CASE WHEN strftime('%d', last_read_at) = '13' AND strftime('%w', last_read_at) = '5' THEN 1 ELSE 0 END),
               SUM(CASE WHEN strftime('%m-%d', last_read_at) = '10-31' THEN 1 ELSE 0 END),
               SUM(CASE WHEN strftime('%m-%d', last_read_at) = '01-01' AND CAST(strftime('%H', last_read_at) AS INTEGER) < 3 THEN 1 ELSE 0 END),
               SUM(CASE WHEN strftime('%w', last_read_at) = '0' AND CAST(strftime('%H', last_read_at) AS INTEGER) = 4 THEN 1 ELSE 0 END),
               SUM(CASE WHEN strftime('%H:%M', last_read_at) = '03:33' THEN 1 ELSE 0 END)
             FROM chapter_history",
        ) {
            if let Ok(row) = stmt.query_row([], |row| {
                Ok((
                    row.get::<_, Option<i64>>(0)?.unwrap_or(0),
                    row.get::<_, Option<i64>>(1)?.unwrap_or(0),
                    row.get::<_, Option<i64>>(2)?.unwrap_or(0),
                    row.get::<_, Option<i64>>(3)?.unwrap_or(0),
                    row.get::<_, Option<i64>>(4)?.unwrap_or(0),
                    row.get::<_, Option<i64>>(5)?.unwrap_or(0),
                    row.get::<_, Option<i64>>(6)?.unwrap_or(0),
                    row.get::<_, Option<i64>>(7)?.unwrap_or(0),
                    row.get::<_, Option<i64>>(8)?.unwrap_or(0),
                ))
            }) {
                special = row;
            }
        }

        let mut monday_morning_reads = 0i64;
        if let Ok(mut stmt) = conn.prepare(
            "SELECT COUNT(1) FROM chapter_history
             WHERE strftime('%w', last_read_at) = '1'
               AND CAST(strftime('%H', last_read_at) AS INTEGER) BETWEEN 5 AND 8",
        ) {
            monday_morning_reads = stmt.query_row([], |row| row.get(0)).unwrap_or(0);
        }

        let double_shift_days: i64 = conn.query_row(
            "SELECT COUNT(1) FROM (
               SELECT date(last_read_at) AS d
               FROM chapter_history
               GROUP BY d
               HAVING SUM(CASE WHEN CAST(strftime('%H', last_read_at) AS INTEGER) < 8 THEN 1 ELSE 0 END) > 0
                  AND SUM(CASE WHEN CAST(strftime('%H', last_read_at) AS INTEGER) >= 22 THEN 1 ELSE 0 END) > 0
             )",
            [],
            |row| row.get(0),
        ).unwrap_or(0);

        let (max_chapters_in_day, max_pages_in_day): (i64, i64) = conn.query_row(
            "SELECT COALESCE(MAX(c), 0), COALESCE(MAX(p), 0) FROM (
               SELECT COUNT(1) AS c,
                      SUM(CASE WHEN is_completed = 1 THEN total_pages ELSE page_index END) AS p
               FROM chapter_history
               GROUP BY date(last_read_at)
             )",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        ).unwrap_or((0, 0));

        let completed_titles: i64 = conn.query_row(
            "SELECT COUNT(DISTINCT manga_id) FROM user_lists WHERE list_type = 'completed'",
            [],
            |row| row.get(0),
        ).unwrap_or(0);

        let mut manga = Vec::new();
        if let Ok(mut stmt) = conn.prepare(
            "SELECT m.slug_url, m.name, m.rus_name, m.cover_url, m.manga_type, m.genres_json, m.chapters_count,
                    COALESCE(m.release_date, '') AS release_date,
                    COUNT(ch.number) AS chapters_read,
                    MIN(ch.last_read_at) AS first_read_at,
                    MAX(ch.last_read_at) AS last_read_at,
                    EXISTS(SELECT 1 FROM user_lists ul WHERE ul.manga_id = m.id AND ul.list_type = 'completed') AS completed
             FROM chapter_history ch
             JOIN manga m ON m.id = ch.manga_id
             GROUP BY m.id
             ORDER BY chapters_read DESC, last_read_at DESC",
        ) {
            if let Ok(rows) = stmt.query_map([], |row| {
                let genres_json: String = row.get(5)?;
                let genres = serde_json::from_str::<Vec<Genre>>(&genres_json)
                    .map(|list| list.into_iter().map(|g| g.name).collect::<Vec<_>>())
                    .unwrap_or_default();
                let release_date: String = row.get(7)?;
                let chapters_read: i64 = row.get(8)?;
                let total_chapters: i64 = row.get(6)?;
                let completed: bool = row.get(11).unwrap_or(false)
                    || (total_chapters > 0 && chapters_read >= total_chapters);
                Ok(AchievementMangaStat {
                    slug_url: row.get(0)?,
                    name: row.get(1)?,
                    rus_name: row.get(2)?,
                    cover_url: row.get(3)?,
                    manga_type: row.get(4)?,
                    genres,
                    release_date,
                    chapters_read,
                    total_chapters,
                    first_read_at: row.get(9)?,
                    last_read_at: row.get(10)?,
                    is_completed: completed,
                })
            }) {
                for item in rows.flatten() {
                    manga.push(item);
                }
            }
        }

        Ok(AchievementSnapshot {
            completed_chapters,
            total_pages_read,
            total_reading_seconds,
            max_session_seconds,
            total_sessions,
            distinct_titles: manga.len() as i64,
            completed_titles,
            max_chapters_in_day,
            max_pages_in_day,
            night_reads: special.0,
            early_reads: special.1,
            evening_reads: special.2,
            weekend_reads: special.3,
            double_shift_days,
            friday_13_reads: special.4,
            halloween_reads: special.5,
            new_year_reads: special.6,
            sunday_night_reads: special.7,
            monday_morning_reads,
            read_at_333: special.8,
            reads_by_hour,
            reads_by_weekday,
            reads_by_month,
            read_dates,
            first_read_at,
            last_read_at,
            manga,
        })
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::{Duration, Local, NaiveDate};
    use rusqlite::Connection;

    fn activity_connection() -> Connection {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(
            "CREATE TABLE chapter_history (
                manga_id INTEGER NOT NULL,
                volume TEXT NOT NULL,
                number TEXT NOT NULL,
                page_index INTEGER DEFAULT 0,
                total_pages INTEGER DEFAULT 0,
                is_completed BOOLEAN DEFAULT 0,
                last_read_at TEXT NOT NULL
            );",
        )
        .unwrap();
        conn
    }

    fn insert_read(conn: &Connection, number: &str, completed: bool, date: NaiveDate) {
        conn.execute(
            "INSERT INTO chapter_history (manga_id, volume, number, page_index, total_pages, is_completed, last_read_at)
             VALUES (1, '1', ?1, 0, 20, ?2, ?3)",
            params![
                number,
                completed,
                format!("{} 12:00:00", date.format("%Y-%m-%d"))
            ],
        )
        .unwrap();
    }

    fn date_key(date: NaiveDate) -> String {
        date.format("%Y-%m-%d").to_string()
    }

    fn monday_of_week(date: NaiveDate) -> NaiveDate {
        date - Duration::days(date.weekday().num_days_from_monday() as i64)
    }

    #[test]
    fn aggregates_completed_chapters_per_day_and_ignores_incomplete() {
        let conn = activity_connection();
        let today = Local::now().date_naive();
        let yesterday = today - Duration::days(1);
        let old = today - Duration::days(40);

        insert_read(&conn, "1", true, today);
        insert_read(&conn, "2", true, today);
        insert_read(&conn, "3", true, yesterday);
        insert_read(&conn, "4", false, today);
        insert_read(&conn, "5", true, old);

        let activity = reading_activity_for_conn(&conn, 30).unwrap();
        let counts: Vec<(String, i64)> = activity
            .days
            .iter()
            .map(|d| (d.date.clone(), d.chapters))
            .collect();
        assert_eq!(
            counts,
            vec![(date_key(yesterday), 1), (date_key(today), 2)]
        );

        let yesterday_is_this_week = today.weekday().num_days_from_monday() > 0;
        assert_eq!(
            activity.this_week_chapters,
            if yesterday_is_this_week { 3 } else { 2 }
        );
        assert_eq!(
            activity.last_week_chapters,
            if yesterday_is_this_week { 0 } else { 1 }
        );
    }

    #[test]
    fn splits_totals_on_monday_week_boundaries() {
        let conn = activity_connection();
        let today = Local::now().date_naive();
        let this_monday = monday_of_week(today);
        let last_monday = this_monday - Duration::days(7);
        let before_last_monday = last_monday - Duration::days(1);

        insert_read(&conn, "1", true, this_monday);
        insert_read(&conn, "2", true, this_monday - Duration::days(1));
        insert_read(&conn, "2b", true, this_monday - Duration::days(1));
        insert_read(&conn, "3", true, last_monday);
        insert_read(&conn, "3b", true, last_monday);
        insert_read(&conn, "3c", true, last_monday);
        insert_read(&conn, "4", true, before_last_monday);

        let activity = reading_activity_for_conn(&conn, 84).unwrap();
        assert_eq!(activity.this_week_chapters, 1);
        assert_eq!(activity.last_week_chapters, 5);

        let keys: Vec<String> = activity.days.iter().map(|d| d.date.clone()).collect();
        assert_eq!(
            keys,
            vec![
                date_key(before_last_monday),
                date_key(last_monday),
                date_key(this_monday - Duration::days(1)),
                date_key(this_monday),
            ]
        );
    }

    #[test]
    fn trims_days_to_requested_window() {
        let conn = activity_connection();
        let today = Local::now().date_naive();
        let window_start = today - Duration::days(9);
        let before_window = window_start - Duration::days(1);

        insert_read(&conn, "1", true, window_start);
        insert_read(&conn, "2", true, before_window);

        let activity = reading_activity_for_conn(&conn, 10).unwrap();
        assert_eq!(activity.days.len(), 1);
        assert_eq!(activity.days[0].date, date_key(window_start));
        assert_eq!(activity.days[0].chapters, 1);

        let only_today = reading_activity_for_conn(&conn, 1).unwrap();
        assert!(only_today.days.is_empty());
    }

    #[test]
    fn short_window_still_reports_last_week_totals() {
        let conn = activity_connection();
        let today = Local::now().date_naive();
        let last_week_day = monday_of_week(today) - Duration::days(1);

        insert_read(&conn, "1", true, last_week_day);

        let activity = reading_activity_for_conn(&conn, 1).unwrap();
        assert!(activity.days.is_empty());
        assert_eq!(activity.this_week_chapters, 0);
        assert_eq!(activity.last_week_chapters, 1);
    }

    fn history_connection() -> Connection {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(
            "CREATE TABLE chapter_history (
                manga_id INTEGER NOT NULL,
                volume TEXT NOT NULL,
                number TEXT NOT NULL,
                page_index INTEGER DEFAULT 0,
                total_pages INTEGER DEFAULT 0,
                is_completed BOOLEAN DEFAULT 0,
                last_read_at TEXT NOT NULL,
                PRIMARY KEY (manga_id, volume, number)
            );",
        )
        .unwrap();
        conn
    }

    #[test]
    fn chapter_history_lists_most_recently_read_first() {
        let conn = history_connection();
        for (number, at) in [
            ("1", "2026-12-24 10:00:00"),
            ("2", "2026-12-24 11:00:00"),
            ("3", "2026-12-24 12:00:00"),
        ] {
            conn.execute(
                "INSERT INTO chapter_history (manga_id, volume, number, page_index, total_pages, is_completed, last_read_at)
                 VALUES (1, '1', ?1, 0, 20, 1, ?2)",
                params![number, at],
            )
            .unwrap();
        }

        let history = chapter_history_for_conn(&conn, 1).unwrap();
        let numbers: Vec<&str> = history.iter().map(|h| h.number.as_str()).collect();
        assert_eq!(numbers, vec!["3", "2", "1"]);

        // Re-reading chapter 1 within the same second must still move it to the top.
        conn.execute(
            "INSERT OR REPLACE INTO chapter_history (manga_id, volume, number, page_index, total_pages, is_completed, last_read_at)
             VALUES (1, '1', '1', 0, 20, 1, '2026-12-24 12:00:00')",
            [],
        )
        .unwrap();
        let history = chapter_history_for_conn(&conn, 1).unwrap();
        assert_eq!(history.first().unwrap().number, "1");
    }

    #[test]
    fn empty_history_returns_zero_activity() {
        let conn = activity_connection();
        let activity = reading_activity_for_conn(&conn, 84).unwrap();
        assert!(activity.days.is_empty());
        assert_eq!(activity.this_week_chapters, 0);
        assert_eq!(activity.last_week_chapters, 0);
    }

    fn continue_connection() -> Connection {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(
            "CREATE TABLE manga (
                id INTEGER PRIMARY KEY,
                slug_url TEXT NOT NULL,
                name TEXT NOT NULL,
                rus_name TEXT DEFAULT '',
                cover_url TEXT DEFAULT '',
                chapters_count INTEGER DEFAULT 0
            );
            CREATE TABLE user_lists (
                manga_id INTEGER NOT NULL,
                list_type TEXT NOT NULL,
                added_at TEXT NOT NULL DEFAULT (datetime('now'))
            );
            CREATE TABLE reading_progress (
                manga_id INTEGER PRIMARY KEY,
                chapter_volume TEXT NOT NULL,
                chapter_number TEXT NOT NULL,
                page_index INTEGER DEFAULT 0,
                scroll_position REAL DEFAULT 0.0,
                last_read_at TEXT NOT NULL
            );
            CREATE TABLE chapter_history (
                manga_id INTEGER NOT NULL,
                volume TEXT NOT NULL,
                number TEXT NOT NULL,
                page_index INTEGER DEFAULT 0,
                total_pages INTEGER DEFAULT 0,
                is_completed BOOLEAN DEFAULT 0,
                last_read_at TEXT NOT NULL
            );
            CREATE TABLE hidden_continue_reading (
                manga_id INTEGER PRIMARY KEY,
                hidden_at TEXT NOT NULL DEFAULT (datetime('now'))
            );
            INSERT INTO manga (id, slug_url, name, rus_name, cover_url, chapters_count)
            VALUES (1, 'one', 'One', 'Первая', '', 10), (2, 'two', 'Two', 'Вторая', '', 10);",
        )
        .unwrap();
        conn
    }

    fn progress(manga_id: i64, number: &str) -> ReadingPosition {
        ReadingPosition {
            manga_id,
            chapter_volume: "1".to_string(),
            chapter_number: number.to_string(),
            page_index: 0,
            scroll_position: 0.0,
            last_read_at: String::new(),
        }
    }

    #[test]
    fn hiding_continue_reading_item_survives_until_read_again() {
        let conn = continue_connection();
        save_reading_progress_for_conn(&conn, &progress(1, "1")).unwrap();
        save_reading_progress_for_conn(&conn, &progress(2, "2")).unwrap();
        assert_eq!(continue_reading_for_conn(&conn).unwrap().len(), 2);

        hide_continue_reading_for_conn(&conn, 1).unwrap();
        let visible = continue_reading_for_conn(&conn).unwrap();
        assert_eq!(visible.len(), 1);
        assert_eq!(visible[0].manga_id, 2);

        save_reading_progress_for_conn(&conn, &progress(1, "2")).unwrap();
        let visible = continue_reading_for_conn(&conn).unwrap();
        assert_eq!(visible.len(), 2);
    }

    fn streak_connection() -> Connection {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(
            "CREATE TABLE reading_streak (
                id INTEGER PRIMARY KEY CHECK (id = 1),
                current_streak INTEGER NOT NULL DEFAULT 0,
                max_streak INTEGER NOT NULL DEFAULT 0,
                last_read_date TEXT NOT NULL DEFAULT '',
                today_chapters_count INTEGER NOT NULL DEFAULT 0,
                total_days_read INTEGER NOT NULL DEFAULT 0,
                total_chapters_read INTEGER NOT NULL DEFAULT 0,
                history_json TEXT NOT NULL DEFAULT '[]'
            );",
        )
        .unwrap();
        conn
    }

    #[test]
    fn expired_streak_resets_the_persisted_counter() {
        let conn = streak_connection();
        conn.execute(
            "INSERT INTO reading_streak
             (id, current_streak, max_streak, last_read_date, today_chapters_count,
              total_days_read, total_chapters_read, history_json)
             VALUES (1, 5, 7, ?1, 3, 10, 20, '[]')",
            params![local_date(3)],
        )
        .unwrap();

        let info = get_reading_streak_for_conn(&conn).unwrap();
        assert_eq!(info.current_streak, 0);
        assert_eq!(info.today_chapters_count, 0);
        let stored_streak: i64 = conn
            .query_row(
                "SELECT current_streak FROM reading_streak WHERE id = 1",
                [],
                |row| row.get(0),
            )
            .unwrap();
        let stored_today: i64 = conn
            .query_row(
                "SELECT today_chapters_count FROM reading_streak WHERE id = 1",
                [],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(stored_streak, 0);
        assert_eq!(stored_today, 0);
    }
}
