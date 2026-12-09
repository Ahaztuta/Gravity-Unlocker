package core

import "fmt"

// Diagnosis is the one thing the panel shows: what is happening, why, and what
// the person can do about it. It exists so that no state is ever presented as a
// raw code or a dead end.
type Diagnosis struct {
	State          string `json:"state"`
	Headline       string `json:"headline"`
	Explanation    string `json:"explanation"`
	Action         string `json:"action"`
	CanPatch       bool   `json:"canPatch"`
	CanRestore     bool   `json:"canRestore"`
	CanDerive      bool   `json:"canDerive"`
	NeedsDeveloper bool   `json:"needsDeveloper"`
}

// Diagnose turns the machine state into a sentence a person can act on.
func Diagnose(install *Install, assessment Assessment, signature string, backups int) Diagnosis {
	if install == nil {
		return Diagnosis{
			State:       "notInstalled",
			Headline:    "Antigravity не найден",
			Explanation: "Клиент не установлен в стандартных папках или лежит в другом месте.",
			Action:      "Установите Antigravity с сайта Google или укажите папку с клиентом.",
		}
	}
	if install.Kind == KindIDE {
		return Diagnosis{
			State:       "unsupportedProduct",
			Headline:    "Это Antigravity IDE, а не Antigravity",
			Explanation: "Antigravity IDE — отдельный продукт на базе VS Code. В нём нет файла, который правит эта программа, поэтому патч к нему неприменим.",
			Action:      "Установите Antigravity с сайта Google. Если он уже установлен, панель выберет его сама.",
		}
	}
	original := signature == "originalGoogle"
	switch assessment.State {
	case StateApplied:
		return Diagnosis{
			State:       assessment.State,
			Headline:    "Патч уже применён",
			Explanation: "В файле клиента найдена замена. Если вы только что установили Antigravity, установщик мог сохранить прежний пропатченный файл.",
			Action:      "Откройте Antigravity. Чтобы пропатчить заново — сначала «Вернуть оригинал».",
			CanRestore:  backups > 0,
		}
	case StateAvailable:
		return Diagnosis{
			State:       assessment.State,
			Headline:    "Всё готово к патчу",
			Explanation: "Клиент оригинальный, профиль подходит к этой сборке.",
			Action:      "Нажмите «Пропатчить».",
			CanPatch:    true,
		}
	case StateNoProfile:
		return Diagnosis{
			State:       assessment.State,
			Headline:    "Нужен патч для этой версии",
			Explanation: "Для этой сборки профиля ещё нет. Он соберётся по вашим файлам, клиент при этом не меняется.",
			Action:      "Нажмите «Подготовить патч для этой версии».",
			CanDerive:   original,
		}
	case StateIntegrityFailure:
		if original {
			return Diagnosis{
				State:       assessment.State,
				Headline:    "Клиент оригинальный, профиль от другой сборки",
				Explanation: "Google пересобирает версии, не меняя номер, поэтому файлы отличаются от тех, по которым собран профиль.",
				Action:      "Нажмите «Пересобрать патч под мой клиент».",
				CanDerive:   true,
			}
		}
		if backups > 0 {
			return Diagnosis{
				State:       assessment.State,
				Headline:    "Клиент изменён другой программой",
				Explanation: "Файлы не совпадают ни с оригиналом, ни с профилем. Патч поверх неизвестного изменения накладывать нельзя.",
				Action:      "Нажмите «Вернуть оригинал», затем пропатчьте заново.",
				CanRestore:  true,
			}
		}
		return Diagnosis{
			State:          assessment.State,
			Headline:       "Клиент изменён, копии оригинала нет",
			Explanation:    "Восстановить не из чего: проверенной копии этого клиента нет.",
			Action:         "Переустановите Antigravity с сайта Google и пропатчьте заново.",
			NeedsDeveloper: false,
		}
	case StatePartial:
		return Diagnosis{
			State:       assessment.State,
			Headline:    "Патч применён частично",
			Explanation: "Часть файлов изменена, часть нет — состояние неоднозначное.",
			Action:      "Верните оригинал и пропатчьте заново.",
			CanRestore:  backups > 0,
		}
	}
	return Diagnosis{
		State:          assessment.State,
		Headline:       "Состояние не распознано",
		Explanation:    fmt.Sprintf("Клиент сообщил состояние %q, профиль — %q.", assessment.State, signature),
		Action:         "Нажмите «Проверить» ещё раз. Если повторится — скопируйте отчёт и пришлите разработчику.",
		NeedsDeveloper: true,
	}
}

// DiagnosisReport is a short, human-readable summary with nothing personal in it.
func DiagnosisReport(version string, install *Install, assessment Assessment, signature Signature, backups int, d Diagnosis) string {
	root, appVersion, arch := "—", "—", "—"
	if install != nil {
		root, appVersion, arch = install.Root, install.Version, install.Architecture
	}
	text := "Gravity Unlocker " + version + "\n"
	text += "Состояние: " + d.State + " — " + d.Headline + "\n"
	text += "Объяснение: " + d.Explanation + "\n"
	text += "Что делать: " + d.Action + "\n\n"
	name := "Antigravity"
	if install != nil && install.Kind == KindIDE {
		name = "Antigravity IDE (не поддерживается)"
	}
	text += name + ": " + appVersion + " (" + arch + ")\n"
	text += "Путь: " + root + "\n"
	text += "Подпись клиента: " + signature.Status + "\n"
	text += "Профиль: " + assessment.Profile + "\n"
	text += "Копий оригинала: " + fmt.Sprint(backups) + "\n"
	for _, target := range assessment.Targets {
		text += "Файл " + target.Path + ": "
		switch {
		case target.MatchesExpected:
			text += "патч\n"
		case target.MatchesOriginal:
			text += "оригинал\n"
		default:
			text += "неизвестно\n"
		}
	}
	if len(assessment.Reasons) > 0 {
		text += "Причины: " + fmt.Sprint(assessment.Reasons) + "\n"
	}
	return text
}
