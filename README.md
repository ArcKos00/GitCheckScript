# GitAutoUpdate

Автоматичне оновлення всіх локальних клонів цільового git-репозиторію через Windows Task Scheduler.

## Як працює

1. **Перевірка еталонного клону** — скрипт робить `git fetch` в `ReferenceClone` і порівнює локальний HEAD з `origin/<Branch>`.
2. **Якщо нових комітів немає** — скрипт завершується (exit 0), рекурсивний пошук не виконується.
3. **Якщо є нові коміти** — спочатку оновлює еталонний клон (`git pull`), потім рекурсивно шукає всі інші клони того ж репозиторію у `SearchRoot` і оновлює кожен.
4. **State-файл** (`state.json`) зберігає останній відомий хеш для кожного клону — при наступному запуску пропускає ті, що вже актуальні.
5. **Логи** пишуться в консоль і файл (один на добу). Файли логів старші за `LogRetentionDays` (за замовчуванням 3 доби) автоматично видаляються.

## Вимоги

- **Windows** з `git` у PATH
- **PowerShell 5.1** або **PowerShell 7+**
- Git-автентифікація налаштована (SSH-ключ або credential helper) — скрипт не запитує пароль
- Права адміністратора **не потрібні**

## Структура файлів

```
GitAutoUpdate/
├── config.json          # Конфігурація (обов'язково заповнити)
├── update-repo.ps1      # Основний скрипт оновлення
├── register-task.ps1    # Реєстрація задачі у Task Scheduler
├── state.json           # Автоматично створюється — стан хешів
└── logs/                # Автоматично створюється — логи по дням
    └── update-repo_2026-02-20.log
```

## Налаштування

Відредагуйте `config.json`:

```json
{
    "RepoUrl": "https://github.com/your-org/your-repo.git",
    "ReferenceClone": "C:\\Projects\\your-repo",
    "SearchRoot": "C:\\Projects",
    "Branch": "main",
    "StateFile": "",
    "LogDir": "",
    "LogRetentionDays": 3
}
```

| Параметр | Обов'язковий | Опис |
|---|---|---|
| `RepoUrl` | Так | URL цільового репозиторію (HTTPS або SSH) |
| `ReferenceClone` | Так | Шлях до еталонного клону для швидкої перевірки нових комітів |
| `SearchRoot` | Так | Коренева папка для рекурсивного пошуку інших клонів |
| `Branch` | Ні | Гілка для відстеження (за замовчуванням: `main`) |
| `StateFile` | Ні | Шлях до файлу стану (за замовчуванням: `state.json` поруч зі скриптом) |
| `LogDir` | Ні | Каталог логів (за замовчуванням: `logs/` поруч зі скриптом) |
| `LogRetentionDays` | Ні | Скільки діб зберігати логи (за замовчуванням: `3`) |

## Запуск

### Вручну

```powershell
# PowerShell 5.1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\update-repo.ps1

# PowerShell 7+
pwsh.exe -NoProfile -ExecutionPolicy Bypass -File .\update-repo.ps1
```

### Реєстрація у Task Scheduler (кожні 30 хвилин)

```powershell
.\register-task.ps1
```

Параметри за замовчуванням:
- **Ім'я задачі**: `GitAutoUpdate`
- **Інтервал**: 30 хвилин
- **Права**: звичайний користувач (без elevation)

Кастомізація:

```powershell
.\register-task.ps1 -TaskName 'MyGitSync' -IntervalMinutes 15
```

Перевірка / ручний запуск задачі:

```powershell
schtasks.exe /Query /TN 'GitAutoUpdate' /V /FO LIST
schtasks.exe /Run /TN 'GitAutoUpdate'
```

Видалення задачі:

```powershell
schtasks.exe /Delete /TN 'GitAutoUpdate' /F
```

## Приклад логу

```
[2026-02-20 14:00:01] [INFO] ═══ Запуск update-repo ═══
[2026-02-20 14:00:01] [INFO] Автоочистка логів: видалено 2 файл(ів) старших за 3 діб
[2026-02-20 14:00:01] [INFO] Еталонний клон: C:\Projects\your-repo
[2026-02-20 14:00:03] [INFO] Виявлено нові коміти: локальний a1b2c3d4 ≠ remote e5f6a7b8
[2026-02-20 14:00:03] [INFO] ── Обробка: C:\Projects\your-repo
[2026-02-20 14:00:04] [INFO]   Оновлено: a1b2c3d4 → e5f6a7b8
[2026-02-20 14:00:04] [INFO] Рекурсивний пошук клонів у: C:\Projects
[2026-02-20 14:00:05] [INFO] Знайдено клонів (крім еталонного): 2
[2026-02-20 14:00:05] [INFO] ── Обробка: C:\Projects\work\your-repo
[2026-02-20 14:00:06] [INFO]   Оновлено: a1b2c3d4 → e5f6a7b8
[2026-02-20 14:00:06] [INFO] ── Обробка: C:\Projects\backup\your-repo
[2026-02-20 14:00:07] [INFO]   Оновлено: a1b2c3d4 → e5f6a7b8
[2026-02-20 14:00:07] [INFO] State збережено: C:\Scripts\GitAutoUpdate\state.json
[2026-02-20 14:00:07] [INFO] ═══ Підсумок: оновлено=3, без змін=0, помилок=0 ═══
```

## Exit-коди

| Код | Значення |
|---|---|
| `0` | Успіх (або нових комітів немає) |
| `1` | Помилка (git не знайдено, невалідний конфіг, помилки при оновленні) |
