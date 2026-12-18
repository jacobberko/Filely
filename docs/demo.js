// Fixed illustrative suggestions and fictional excerpts from Sources/Filely/DemoController.swift.
const samples = [
  {
    name: 'Alex Morgan — Resume.pdf',
    reason: 'Most recent matching version',
    text: 'ALEX MORGAN\nSoftware Engineer\n\nExperience\nSoftware engineering internship: built reliable backend services.\n\nProjects\nOn-device machine learning and native macOS productivity tools.\n\nSkills\nSwift, Python, model evaluation, product development.'
  },
  {
    name: 'Alex Morgan — Resume 2024.pdf',
    reason: 'Filename matches “resume”',
    text: 'ALEX MORGAN\nSoftware engineering resume\n\nEducation and early coursework\nAn older resume, before the latest internship and projects.'
  },
  {
    name: 'Project portfolio.pdf',
    reason: 'Document text matches “projects”',
    text: 'PROJECT PORTFOLIO\nSoftware engineering projects\n\nA collection of native applications, machine learning experiments, and web tools. Includes project descriptions and architecture notes.'
  }
]

const picker = document.querySelector('#picker')
const toggle = document.querySelector('#toggle')
const choose = document.querySelector('#choose')
const statusLine = document.querySelector('#status')
const preview = document.querySelector('#preview')
const promptText = statusLine.textContent

function showPreview(sample) {
  preview.querySelector('strong').textContent = sample.name
  preview.querySelector('p').textContent = sample.text
  preview.showModal()
}

samples.forEach((sample, i) => {
  const row = document.createElement('div')
  row.className = 'row'
  row.innerHTML = `
    <label>
      <input type="radio" name="file" value="${i}" ${i === 0 ? 'checked' : ''}>
      <span class="pdf" aria-hidden="true">PDF</span>
      <span>${sample.name}<small>${sample.reason}</small></span>
    </label>
    <button type="button" aria-label="Preview ${sample.name}" title="Preview ${sample.name}">
      <svg aria-hidden="true"><use href="#eye"/></svg>
    </button>`
  row.querySelector('button').addEventListener('click', () => showPreview(sample))
  document.querySelector('#files').append(row)
})

function setChosen(selected) {
  choose.querySelector('span').textContent = selected ? 'Selected for sample email' : 'Choose sample file'
  choose.querySelector('use').setAttribute('href', selected ? '#tick' : '#clip')
  statusLine.textContent = selected ? samples[picker.elements.file.value].name : promptText
  choose.classList.toggle('chosen', selected)
}

function setPickerOpen(open) {
  picker.hidden = !open
  toggle.setAttribute('aria-expanded', String(open))
  toggle.querySelector('span').textContent = open ? 'Hide file suggestions' : 'Show file suggestions'
  if (open) picker.querySelector('input:checked').focus()
  else toggle.focus()
}

picker.addEventListener('change', () => setChosen(false))
picker.addEventListener('submit', event => {
  event.preventDefault()
  setChosen(true)
})
picker.addEventListener('keydown', event => {
  if (event.key === 'Escape') setPickerOpen(false)
  if (event.key === ' ' && event.target.matches('input:checked')) {
    event.preventDefault()
    showPreview(samples[picker.elements.file.value])
  }
})
toggle.addEventListener('click', () => setPickerOpen(picker.hidden))
document.querySelector('#dismiss').addEventListener('click', () => setPickerOpen(false))

const copy = document.querySelector('#copy-commands')
const commands = document.querySelector('#commands')
let resetText
copy.addEventListener('click', async () => {
  const label = copy.querySelector('span')
  clearTimeout(resetText)
  try {
    await navigator.clipboard.writeText(commands.textContent)
    label.textContent = 'Copied'
  } catch {
    const range = document.createRange()
    range.selectNodeContents(commands)
    const selection = window.getSelection()
    selection.removeAllRanges()
    selection.addRange(range)
    label.textContent = 'Press ⌘C'
  }
  resetText = setTimeout(() => { label.textContent = 'Copy' }, 2400)
})
