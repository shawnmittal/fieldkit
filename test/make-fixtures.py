"""Regenerate the binary test fixtures. Run with the bundle's Python:

    dist/gemma-portable-test/python/bin/python3 -I test/make-fixtures.py test/fixtures

The facts in them are invented and appear nowhere else, so a right answer can only come
from the document.
"""
import sys
import zipfile

from openpyxl import Workbook
from PIL import Image, ImageDraw, ImageFont
from pptx import Presentation

out = sys.argv[1]

# Word: minimal hand-made .docx
document = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
<w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Staff memo 12: harbour crane inspection</w:t></w:r></w:p>
<w:p><w:r><w:t>The north crane is inspected every 45 days by Tobias Eklund-Reyes.</w:t></w:r></w:p>
<w:p><w:r><w:t>Its rated load is 18.5 tonnes and the inspection form is number HC-209.</w:t></w:r></w:p>
</w:body></w:document>"""
with zipfile.ZipFile(f"{out}/staff-memo.docx", "w", zipfile.ZIP_DEFLATED) as z:
    z.writestr("[Content_Types].xml", '<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>')
    z.writestr("_rels/.rels", '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>')
    z.writestr("word/document.xml", document)

# Excel
book = Workbook()
sheet = book.active
sheet.title = "Fuel"
sheet.append(["Depot", "Litres delivered", "Supplier"])
sheet.append(["Marrow Point", 4310, "Halden Fuels"])
sheet.append(["Sable Quay", 2975, "Orrin & Daughters"])
book.save(f"{out}/fuel-deliveries.xlsx")

# PowerPoint
deck = Presentation()
slide = deck.slides.add_slide(deck.slide_layouts[1])
slide.shapes.title.text = "Tunnel survey results"
slide.placeholders[1].text = "The tunnel is 1,284 metres long.\nSurvey lead: Priya Vasquez-Holm."
deck.save(f"{out}/tunnel-survey.pptx")

# A scan: a PDF whose only page is a picture of text, and the same thing as a PNG
image = Image.new("RGB", (1240, 700), "white")
draw = ImageDraw.Draw(image)
font = ImageFont.load_default(size=44)
draw.text((70, 80), "NOTICE TO KEYHOLDERS", fill="black", font=font)
draw.text((70, 220), "The archive vault combination is 31-7-44.", fill="black", font=font)
draw.text((70, 320), "Keys are returned to Odalys Brennan-Shah", fill="black", font=font)
draw.text((70, 400), "before 17:30 each day.", fill="black", font=font)
image.save(f"{out}/scanned-notice.pdf", "PDF", resolution=150)
image.save(f"{out}/keyholder-notice.png")
